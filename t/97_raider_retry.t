#!/usr/bin/env perl
# ABSTRACT: A retryable provider error is retried with backoff on the raid's loop; anything else ends the raid at once
use strict;
use warnings;
use Test2::V0;
use IO::Async::Loop;
use Langertha::Engine::OpenAI;
use Langertha::Raider;

# karr k203: core does not retry (core ADR 0042 section 6); the raid loop
# does, from Langertha::Error->is_retryable and ->retry_after. A failed model
# request used to end the raid on the first non-2xx answer.

plan skip_all => 'this Langertha throws no Langertha::Error (0.507 or later)'
  unless eval { require Langertha::Error; 1 };

{
  # A real OpenAI engine whose only override is the HTTP round trip, so the
  # failed answers are read -- and classified -- exactly as core does it.
  # `answers` is the script: [ $status, \@headers, $body ] per request, or a
  # plain string for a request that fails without an answer; when it runs out
  # the last entry repeats.
  package RetryEngine;
  use Moose;
  use HTTP::Response;
  extends 'Langertha::Engine::OpenAI';
  has _loop    => (is => 'ro', default => sub { IO::Async::Loop->new });
  has answers  => (is => 'ro', required => 1);
  has requests => (is => 'rw', default => 0);
  sub async_loop { $_[0]->_loop }
  sub async_request_f {
    my ( $self ) = @_;
    my $answers = $self->answers;
    my $answer = $answers->[ $self->requests < @$answers ? $self->requests : -1 ];
    $self->requests($self->requests + 1);
    return $self->_loop->delay_future(after => 0)->then_fail($answer, 'http') unless ref $answer;
    my ( $status, $headers, $body ) = @$answer;
    my $http = HTTP::Response->new($status, 'Status '.$status,
      [ 'Content-Type' => 'application/json', @$headers ],
      ref $body ? $self->json->encode($body) : $body);
    return $self->_loop->delay_future(after => 0)->then_done($http);
  }
  __PACKAGE__->meta->make_immutable;
}

{
  # The raider with the wait taken out: every backoff is recorded and over at
  # once, and the jitter is 0, so the waits are exact.
  package RetryRaider;
  use Moose;
  extends 'Langertha::Raider';
  has waits => (is => 'ro', default => sub { [] });
  sub _retry_delay_f {
    my ( $self, $state, $seconds ) = @_;
    push @{$self->waits}, $seconds;
    return $state->{engine}->async_loop->delay_future(after => 0);
  }
  sub _retry_jitter { 0 }
  __PACKAGE__->meta->make_immutable;
}

my $OK = [ 200, [], {
  id => 'r1', model => 'gpt-test',
  choices => [ { index => 0, finish_reason => 'stop',
    message => { role => 'assistant', content => 'hello there' } } ],
} ];

sub failure {
  my ( $status, $message, %o ) = @_;
  return [ $status, $o{headers} // [],
    { error => { message => $message, type => $o{type} // 'server_error',
      defined $o{code} ? ( code => $o{code} ) : () } } ];
}

my @inline_tools = ({
  name => 'noop', description => 'no-op',
  input_schema => { type => 'object', properties => {} },
  code => sub { $_[0]->text_result('ok') },
});

# A raider over the scripted answers; returns it with its engine and the
# list its retry events are collected in.
sub raider_for {
  my ( $answers, %args ) = @_;
  my $class = delete $args{class} // 'RetryRaider';
  my $engine = RetryEngine->new(api_key => 'x', answers => $answers);
  my @retries;
  my $raider = $class->new(
    engine                => $engine,
    no_session_embeddings => 1,
    tools                 => \@inline_tools,
    _on_retry             => sub {
      my ( $r, %info ) = @_;
      push @retries, { %info, end_reason => $r->_end_reason };
    },
    %args,
  );
  return ( $raider, $engine, \@retries );
}

# Runs the raid under an alarm, so a hang fails the test instead of stalling CI.
sub raid_result {
  my ( $raider ) = @_;
  my ( $result, $err );
  {
    local $@;
    $result = eval {
      local $SIG{ALRM} = sub { die "TIMEOUT: raid hung\n" };
      alarm 10;
      my $r = $raider->raid('hi');
      alarm 0;
      $r;
    };
    $err = $@;
    alarm 0;
  }
  return ( $result, $err );
}

subtest 'a 429 with Retry-After waits what the provider asked for, then goes on' => sub {
  my ( $raider, $engine, $retries ) = raider_for([
    failure(429, 'slow down', type => 'rate_limit_error', headers => [ 'Retry-After' => 7 ]),
    $OK,
  ]);
  my ( $result, $err ) = raid_result($raider);
  is($err, '', 'the raid does not die');
  is("$result", 'hello there', 'the answer of the second attempt');
  is($engine->requests, 2, 'two requests');
  is($raider->waits, [ 7 ], 'waited the Retry-After, not the backoff');
  is($retries, [ { attempt => 1, max_attempts => 5, wait => 7, kind => 'rate_limit', status => 429,
    end_reason => undef } ], 'the retry is reported: attempt, cap, wait, kind, status');
  is($raider->_end_reason, undef, 'a raid that recovered has no end reason');
  is($raider->metrics->{iterations}, 1, 'the retried call is one iteration');
};

subtest 'a 529 is retried as overloaded, with the backoff' => sub {
  my ( $raider, $engine, $retries ) = raider_for([ failure(529, 'overloaded'), $OK ]);
  my ( $result, $err ) = raid_result($raider);
  is($err, '', 'the raid does not die');
  is("$result", 'hello there', 'the answer');
  is($raider->waits, [ 1 ], 'the first backoff is retry_base_delay');
  like($retries, [ { attempt => 1, kind => 'overloaded', status => 529 } ], 'reported as overloaded');
};

subtest 'a 500 is retried; the backoff doubles' => sub {
  my ( $raider, $engine, $retries ) = raider_for(
    [ failure(500, 'oops'), failure(500, 'oops'), failure(500, 'oops'), $OK ],
    retry_base_delay => 0.5 );
  my ( $result, $err ) = raid_result($raider);
  is($err, '', 'the raid does not die');
  is("$result", 'hello there', 'the answer of the fourth attempt');
  is($engine->requests, 4, 'four requests');
  is($raider->waits, [ 0.5, 1, 2 ], 'retry_base_delay, doubled per attempt');
  is([ map { $_->{attempt} } @$retries ], [ 1, 2, 3 ], 'every retry is reported');
};

subtest 'the backoff stops growing at retry_max_delay and carries jitter' => sub {
  my ( $raider ) = raider_for(
    [ ( failure(503, 'busy') ) x 3, $OK ], retry_base_delay => 4, retry_max_delay => 6 );
  raid_result($raider);
  is($raider->waits, [ 4, 6, 6 ], 'capped');

  {
    package JitterRaider;
    use Moose;
    extends 'RetryRaider';
    sub _retry_jitter { Langertha::Raider::_retry_jitter(@_) }
    __PACKAGE__->meta->make_immutable;
  }
  ( $raider ) = raider_for([ failure(503, 'busy'), $OK ], class => 'JitterRaider', retry_base_delay => 8 );
  raid_result($raider);
  my ( $wait ) = @{$raider->waits};
  ok($wait >= 8 && $wait <= 10, 'the wait is the backoff plus up to a quarter of it')
    or diag 'waited '.$wait;
};

subtest 'an error that cannot succeed as sent ends the raid at once' => sub {
  for my $case (
    [ 'a 400'              => failure(400, 'bad request body', type => 'invalid_request_error') ],
    [ 'a 401'              => failure(401, 'bad key', type => 'authentication_error') ],
    [ 'a used-up quota'    => failure(429, 'pay first', type => 'insufficient_quota', code => 'insufficient_quota') ],
    [ 'a prompt too long'  => failure(400, 'too long', code => 'context_length_exceeded') ],
    [ 'x-should-retry: false' => failure(500, 'do not', headers => [ 'x-should-retry' => 'false' ]) ],
  ) {
    my ( $name, $answer ) = @$case;
    my ( $raider, $engine, $retries ) = raider_for([ $answer, $OK ]);
    my ( $result, $err ) = raid_result($raider);
    ok(ref $err && $err->isa('Langertha::Error'), $name.': the raid dies with the Langertha::Error');
    is($engine->requests, 1, $name.': one request');
    is($raider->waits, [], $name.': no wait');
    is($retries, [], $name.': no retry reported');
    is($raider->_end_reason, 'engine_error', $name.': end reason engine_error');
  }
};

subtest 'the body of the failed answer is in the error' => sub {
  my ( $raider ) = raider_for([ failure(400, 'the model does not like this') ]);
  my ( undef, $err ) = raid_result($raider);
  like("$err", qr/\ARetryEngine request failed: 400 /, 'the text names the engine and the status');
  like("$err", qr/the model does not like this/, 'and shows the body');
  like($err->body, qr/the model does not like this/, 'the whole body is on the object');
  is($err->status, 400, 'with the status');
};

subtest 'the attempt cap: the last error ends the raid' => sub {
  my ( $raider, $engine, $retries ) = raider_for([ failure(503, 'still busy') ], max_retries => 2);
  my ( $result, $err ) = raid_result($raider);
  unlike("$err", qr/TIMEOUT/, 'the raid does not hang');
  like("$err", qr/request failed: 503 .*still busy/, 'the raid dies with the last error');
  is($engine->requests, 3, 'the first attempt and two retries');
  is($raider->waits, [ 1, 2 ], 'two waits');
  is([ map { [ @$_{qw( attempt max_attempts end_reason )} ] } @$retries ], [ [ 1, 3, undef ], [ 2, 3, undef ] ],
    'both retries reported, no end reason while retrying');
  is($raider->_end_reason, 'engine_error', 'engine_error after the last attempt');
};

subtest 'max_retries 0 turns retrying off' => sub {
  my ( $raider, $engine, $retries ) = raider_for([ failure(503, 'busy'), $OK ], max_retries => 0);
  my ( undef, $err ) = raid_result($raider);
  like("$err", qr/request failed: 503 /, 'the raid dies with the first error');
  is($engine->requests, 1, 'one request');
  is($retries, [], 'nothing reported');
};

subtest 'a Retry-After longer than retry_max_delay is not waited for' => sub {
  my ( $raider, $engine, $retries ) = raider_for([
    failure(429, 'come back in an hour', type => 'rate_limit_error', headers => [ 'Retry-After' => 3600 ]),
    $OK,
  ]);
  my ( undef, $err ) = raid_result($raider);
  like("$err", qr/request failed: 429 /, 'the raid dies with the error');
  is($engine->requests, 1, 'one request');
  is($raider->waits, [], 'no wait');
  is($raider->_end_reason, 'engine_error', 'end reason engine_error');
};

subtest 'a request that fails without an answer is not retried' => sub {
  # Net::Async::HTTP reports a refused or dropped connection as a plain text;
  # core's reading of it is not public (langertha#457).
  my ( $raider, $engine, $retries ) = raider_for([ 'Connection refused', $OK ]);
  my ( undef, $err ) = raid_result($raider);
  like("$err", qr/Connection refused/, 'the raid dies with the transport text');
  is($engine->requests, 1, 'one request');
  is($retries, [], 'no retry');
  is($raider->_end_reason, 'engine_error', 'end reason engine_error');
};

subtest 'a cancel during the wait ends the raid as cancelled' => sub {
  # The real wait, on the raid's loop: half a minute, cut short by the cancel.
  my $raider;
  my $engine = RetryEngine->new(api_key => 'x', answers => [ failure(503, 'busy'), $OK ]);
  $raider = Langertha::Raider->new(
    engine                => $engine,
    no_session_embeddings => 1,
    tools                 => \@inline_tools,
    retry_base_delay      => 30,
    _on_retry             => sub {
      $engine->async_loop->watch_time(after => 0.05, code => sub { $raider->cancel });
    },
  );
  my $t0 = time;
  my ( $result, $err ) = raid_result($raider);
  is($err, '', 'the raid does not die');
  ok($result && $result->is_cancelled, 'the result is cancelled');
  ok(time - $t0 < 8, 'the wait was cut short');
  is($engine->requests, 1, 'no second request');
  is($raider->_end_reason, undef, 'not an engine error');
  ok(!$raider->cancel_requested, 'the cancel request ended with the raid');
};

done_testing;
