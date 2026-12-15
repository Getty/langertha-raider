#!/usr/bin/env perl
# ABSTRACT: A request the provider refuses as too long is compacted and sent again once per turn; a second refusal ends the raid
use strict;
use warnings;
use Test2::V0;
use IO::Async::Loop;
use Langertha::Engine::OpenAI;
use Langertha::Plugin;
use Langertha::Raider;

# karr k211, ADR 0037 section 4: the safety net under a context budget that is
# too high for the model (the 48_000 fallback) or a token estimate that is off.

plan skip_all => 'this Langertha throws no Langertha::Error (0.507 or later)'
  unless eval { require Langertha::Error; 1 };

{
  # As in t/97_raider_retry.t: a real OpenAI engine whose only override is the
  # HTTP round trip. `answers` is the script: [ $status, \@headers, $body ] per
  # request, or 'hang' for one that never completes; when it runs out the last
  # entry repeats. `sent` keeps the messages of every request.
  package TooLongEngine;
  use Moose;
  use HTTP::Response;
  extends 'Langertha::Engine::OpenAI';
  has _loop   => (is => 'ro', default => sub { IO::Async::Loop->new });
  has answers => (is => 'ro', required => 1);
  has sent    => (is => 'ro', default => sub { [] });
  sub async_loop { $_[0]->_loop }
  sub requests { scalar @{ $_[0]->sent } }
  sub async_request_f {
    my ( $self, $request ) = @_;
    my $answers = $self->answers;
    my $answer = $answers->[ $self->requests < @$answers ? $self->requests : -1 ];
    push @{ $self->sent }, $self->json->decode($request->content)->{messages};
    return $self->_loop->new_future if !ref $answer && $answer eq 'hang';
    my ( $status, $headers, $body ) = @$answer;
    my $http = HTTP::Response->new($status, 'Status '.$status,
      [ 'Content-Type' => 'application/json', @$headers ],
      ref $body ? $self->json->encode($body) : $body);
    return $self->_loop->delay_future(after => 0)->then_done($http);
  }
  __PACKAGE__->meta->make_immutable;
}

{
  # Counts the hooks around a model turn.
  package TooLongPlugin;
  use Moose;
  use Future::AsyncAwait;
  extends 'Langertha::Plugin';
  has log => (is => 'ro', default => sub { [] });
  async sub plugin_before_llm_call {
    my ( $self, $conversation, $iteration ) = @_;
    push @{$self->log}, 'before '.$iteration;
    return $conversation;
  }
  async sub plugin_after_llm_response {
    my ( $self, $data, $iteration, $call ) = @_;
    push @{$self->log}, 'after '.$iteration.' attempts '.$call->{attempts};
    return $data;
  }
  async sub plugin_llm_call_failed {
    my ( $self, $error, $iteration, $call ) = @_;
    push @{$self->log}, 'failed '.$iteration.' '.$error->kind.' attempts '.$call->{attempts};
    return;
  }
  __PACKAGE__->meta->make_immutable;
}

sub answer {
  my ( $text ) = @_;
  return [ 200, [], {
    id => 'r1', model => 'gpt-test',
    choices => [ { index => 0, finish_reason => 'stop',
      message => { role => 'assistant', content => $text } } ],
  } ];
}

my $calls = 0;
sub tool_call {
  return [ 200, [], {
    id => 'r1', model => 'gpt-test',
    choices => [ { index => 0, finish_reason => 'tool_calls',
      message => { role => 'assistant', content => undef, tool_calls => [
        { id => 'call'.++$calls, type => 'function', function => { name => 'bulk', arguments => '{}' } },
      ] } } ],
  } ];
}

# What OpenAI answers a prompt over the window with: kind context_exceeded.
my $TOO_LONG = [ 400, [], { error => {
  message => 'This model\'s maximum context length is 100 tokens.',
  type    => 'invalid_request_error',
  code    => 'context_length_exceeded',
} } ];

my @inline_tools = ({
  name => 'bulk', description => 'a lot of output',
  input_schema => { type => 'object', properties => {} },
  code => sub { $_[0]->text_result('bulk ' x 400) },
});

# A raider over the scripted answers; returns it with its engine, the list
# its compaction reports are collected in and its plugin's log.
sub raider_for {
  my ( $answers, %args ) = @_;
  my $engine = TooLongEngine->new(api_key => 'x', answers => $answers);
  my @compactions;
  my $raider = Langertha::Raider->new(
    engine                => $engine,
    no_session_embeddings => 1,
    tools                 => \@inline_tools,
    plugins               => [ '+TooLongPlugin' ],
    _on_compact           => sub {
      my ( $r, %info ) = @_;
      push @compactions, { %info };
    },
    %args,
  );
  return ( $raider, $engine, \@compactions, $raider->plugin_instances->[0]->log );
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

sub roles { [ map { $_->{role} } @{ $_[0] } ] }

subtest 'the oldest tool exchanges go, the turn is sent again and answers' => sub {
  my ( $raider, $engine, $compactions, $log ) = raider_for(
    [ tool_call(), tool_call(), tool_call(), $TOO_LONG, answer('made it') ]);
  my ( $result, $err ) = raid_result($raider);
  is($err, '', 'the raid does not die');
  is("$result", 'made it', 'the answer of the second attempt');
  is($engine->requests, 5, 'five requests: three tool turns, the refused one, the one sent again');
  is(roles($engine->sent->[3]), [qw( user assistant tool assistant tool assistant tool )],
    'the refused request carried three tool exchanges');
  is(roles($engine->sent->[4]), [qw( user assistant tool )], 'the one sent again only the most recent');
  is($engine->sent->[4][1]{tool_calls}[0]{id}, $engine->sent->[3][5]{tool_calls}[0]{id},
    'the most recent exchange, call and result together');
  is($compactions, [ { reason => 'context_exceeded', dropped => 4, summarized => 0, tokens => D() } ],
    'the compaction is reported: reason, dropped, summarized, tokens');
  ok($compactions->[0]{tokens} > 800, 'about the tokens of the two dropped results');
  is($log, [ 'before 1', 'after 1 attempts 1', 'before 2', 'after 2 attempts 1', 'before 3', 'after 3 attempts 1',
    'before 4', 'after 4 attempts 2' ], 'one turn to the plugins, two attempts; plugin_llm_call_failed never fired');
  is($raider->_end_reason, undef, 'a raid that recovered has no end reason');
  is($raider->metrics->{iterations}, 4, 'the turn sent twice is one iteration');
};

subtest 'the aim is half of the conversation: later exchanges stay' => sub {
  my ( $raider, $engine, $compactions ) = raider_for(
    [ ( tool_call() ) x 6, $TOO_LONG, answer('made it') ]);
  my ( $result, $err ) = raid_result($raider);
  is($err, '', 'the raid does not die');
  is($compactions, [ { reason => 'context_exceeded', dropped => 8, summarized => 0, tokens => D() } ],
    'four of six exchanges dropped: the first number that sheds at least half');
  is(roles($engine->sent->[7]), [qw( user assistant tool assistant tool )],
    'the request sent again keeps the user turn and the two most recent exchanges');
};

subtest 'without tool exchanges to drop the history from before the raid is summarised' => sub {
  my ( $raider, $engine, $compactions ) = raider_for([ $TOO_LONG, answer('THE SUMMARY'), answer('made it') ]);
  my @old = ( { role => 'user', content => 'old question '.( 'x ' x 300 ) },
    { role => 'assistant', content => 'old answer '.( 'y ' x 300 ) } );
  $raider->history([ @old ]);
  my ( $result, $err ) = raid_result($raider);
  is($err, '', 'the raid does not die');
  is("$result", 'made it', 'the answer');
  is($engine->requests, 3, 'three requests: the refused one, the summary, the turn again');
  is(roles($engine->sent->[0]), [qw( user assistant user )], 'the refused request: history and the new turn');
  is(roles($engine->sent->[1]), [qw( system user assistant user )], 'the summary request: prompt, history, the ask');
  is($engine->sent->[2], [ { role => 'assistant', content => 'THE SUMMARY' }, { role => 'user', content => 'hi' } ],
    'the turn again: the summary in place of the history, then the new turn');
  is($compactions, [ { reason => 'context_exceeded', dropped => 0, summarized => 1, tokens => D() } ],
    'reported as summarized');
  is($raider->history, [ { role => 'assistant', content => 'THE SUMMARY' }, { role => 'user', content => 'hi' },
    { role => 'assistant', content => 'made it' } ], 'the history goes on from the summary');
};

subtest 'a second refusal of the turn ends the raid with that error' => sub {
  my ( $raider, $engine, $compactions, $log ) = raider_for([ tool_call(), tool_call(), $TOO_LONG ]);
  my ( $result, $err ) = raid_result($raider);
  ok(ref $err && $err->isa('Langertha::Error'), 'the raid dies with the Langertha::Error');
  is($err->kind, 'context_exceeded', 'kind context_exceeded');
  is($engine->requests, 4, 'four requests: two tool turns, the refused one, one more -- not a third');
  is(scalar @$compactions, 1, 'compacted once');
  is($raider->_end_reason, 'engine_error', 'end reason engine_error');
  is([ grep { /failed/ } @$log ], [ 'failed 3 context_exceeded attempts 2' ],
    'plugin_llm_call_failed fires once, when the turn is given up');
};

subtest 'nothing to compact: the raid ends at once' => sub {
  my ( $raider, $engine, $compactions, $log ) = raider_for([ $TOO_LONG ]);
  my ( $result, $err ) = raid_result($raider);
  ok(ref $err && $err->isa('Langertha::Error') && $err->kind eq 'context_exceeded', 'the raid dies with the error');
  is($engine->requests, 1, 'the same request is not sent twice');
  is($compactions, [], 'no compaction reported');
  is($raider->_end_reason, 'engine_error', 'end reason engine_error');
  is([ grep { /failed/ } @$log ], [ 'failed 1 context_exceeded attempts 1' ], 'plugin_llm_call_failed fires once');
};

subtest 'a summary that fails: the raid ends with the refusal, not with the summary error' => sub {
  my ( $raider, $engine, $compactions ) = raider_for(
    [ $TOO_LONG, [ 400, [], { error => { message => 'summary broke', type => 'invalid_request_error' } } ] ]);
  $raider->history([ { role => 'user', content => 'old '.( 'x ' x 300 ) }, { role => 'assistant', content => 'old' } ]);
  my ( $result, $err ) = raid_result($raider);
  ok(ref $err && $err->isa('Langertha::Error') && $err->kind eq 'context_exceeded', 'the error of the turn');
  is($engine->requests, 2, 'the refused request and the summary (a 400 is not retried)');
  is($compactions, [], 'nothing was compacted');
  is(scalar @{ $raider->history }, 2, 'the history is as it was');
};

subtest 'a retryable summary failure, retries off: the raid still ends with the refusal' => sub {
  my ( $raider, $engine, $compactions ) = raider_for(
    [ $TOO_LONG, [ 500, [], { error => { message => 'summary broke', type => 'server_error' } } ] ],
    max_retries => 0 );
  $raider->history([ { role => 'user', content => 'old '.( 'x ' x 300 ) }, { role => 'assistant', content => 'old' } ]);
  my ( $result, $err ) = raid_result($raider);
  ok(ref $err && $err->isa('Langertha::Error') && $err->kind eq 'context_exceeded', 'the error of the turn');
  is($engine->requests, 2, 'the refused request and the summary, no retry');
  is($compactions, [], 'nothing was compacted');
  is(scalar @{ $raider->history }, 2, 'the history is as it was');
};

subtest 'a cancel while the history is summarised ends the raid as cancelled' => sub {
  my ( $raider, $engine, $compactions, $log ) = raider_for([ $TOO_LONG, 'hang' ]);
  $raider->history([ { role => 'user', content => 'old '.( 'x ' x 300 ) }, { role => 'assistant', content => 'old' } ]);
  $engine->async_loop->watch_time(after => 0.05, code => sub { $raider->cancel });
  my $t0 = time;
  my ( $result, $err ) = raid_result($raider);
  is($err, '', 'the raid does not die');
  ok($result && $result->is_cancelled, 'the result is cancelled');
  ok(time - $t0 < 8, 'the summary was cut short');
  is($engine->requests, 2, 'no request after the summary');
  is($compactions, [], 'no compaction reported');
  is($raider->_end_reason, undef, 'not an engine error');
  is([ grep { /failed/ } @$log ], [], 'plugin_llm_call_failed does not fire for a cancel');
  is(scalar @{ $raider->history }, 2, 'the history is as it was');
  ok(!$raider->cancel_requested, 'the cancel request ended with the raid');
};

subtest 'once per turn: a later turn is compacted again' => sub {
  my ( $raider, $engine, $compactions ) = raider_for(
    [ tool_call(), tool_call(), $TOO_LONG, tool_call(), tool_call(), $TOO_LONG, answer('made it') ]);
  my ( $result, $err ) = raid_result($raider);
  is($err, '', 'the raid does not die');
  is("$result", 'made it', 'the answer');
  is(scalar @$compactions, 2, 'two turns, two compactions');
};

done_testing;
