#!/usr/bin/env perl
# ABSTRACT: the summary request of compress_history_f is retried like the main model call (k223 item 2)
use strict;
use warnings;
use Test2::V0;
use IO::Async::Loop;
use Langertha::Engine::OpenAI;
use Langertha::Raider;

plan skip_all => 'this Langertha throws no Langertha::Error (0.507 or later)'
  unless eval { require Langertha::Error; 1 } && Langertha::Engine::OpenAI->can('chat_response');

{
  # A real OpenAI engine whose only override is the HTTP round trip (as t/97):
  # `answers` is [ $status, \@headers, $body ] per request, the last repeats.
  package CompressRetryEngine;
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
    my ( $status, $headers, $body ) = @{ $answers->[ $self->requests < @$answers ? $self->requests : -1 ] };
    $self->requests($self->requests + 1);
    my $http = HTTP::Response->new($status, 'Status '.$status,
      [ 'Content-Type' => 'application/json', @$headers ], $self->json->encode($body));
    return $self->_loop->delay_future(after => 0)->then_done($http);
  }
  __PACKAGE__->meta->make_immutable;
}

my $OK = [ 200, [], { id => 'c1', model => 'gpt-test',
  choices => [ { index => 0, finish_reason => 'stop', message => { role => 'assistant', content => 'a concise summary' } } ] } ];
sub failure {
  my ( $status, $message, %o ) = @_;
  return [ $status, $o{headers} // [], { error => { message => $message, type => $o{type} // 'server_error' } } ];
}

sub raider_for {
  my ( $answers, %args ) = @_;
  my $engine = CompressRetryEngine->new(api_key => 'x', answers => $answers);
  my $raider = Langertha::Raider->new(
    engine => $engine, no_session_embeddings => 1, retry_base_delay => 0.01, retry_max_delay => 0.05,
    history => [ { role => 'user', content => 'a turn to summarize' } ], %args );
  return ( $raider, $engine );
}

sub compress {
  my ( $raider ) = @_;
  my ( $summary, $err );
  {
    local $@;
    $summary = eval {
      local $SIG{ALRM} = sub { die "TIMEOUT: compression hung\n" };
      alarm 10;
      my $s = $raider->compress_history;
      alarm 0;
      $s;
    };
    $err = $@;
    alarm 0;
  }
  return ( $summary, $err );
}

subtest 'a rate limit on the summary request is retried, then the summary is taken' => sub {
  my ( $raider, $engine ) = raider_for([ failure(429, 'slow down', type => 'rate_limit_error'), $OK ]);
  my ( $summary, $err ) = compress($raider);
  is $err, '', 'compression does not die';
  is $summary, 'a concise summary', 'the summary of the second attempt';
  is $engine->requests, 2, 'two requests: the failed one and the retry';
  is $raider->history, [ { role => 'assistant', content => 'a concise summary' } ], 'the history is replaced';
};

subtest 'the retry settings of the main call apply: max_retries is the cap' => sub {
  my ( $raider, $engine ) = raider_for([ failure(503, 'still busy') ], max_retries => 2);
  my ( undef, $err ) = compress($raider);
  like "$err", qr/still busy/, 'the last error ends the compression';
  is $engine->requests, 3, 'the first attempt and two retries';
  is $raider->history, [ { role => 'user', content => 'a turn to summarize' } ], 'the history is untouched';
};

subtest 'an error that cannot succeed as sent is not retried' => sub {
  my ( $raider, $engine ) = raider_for([ failure(400, 'bad request', type => 'invalid_request_error'), $OK ]);
  my ( undef, $err ) = compress($raider);
  like "$err", qr/bad request/, 'compression dies with the error';
  is $engine->requests, 1, 'one request';
};

done_testing;
