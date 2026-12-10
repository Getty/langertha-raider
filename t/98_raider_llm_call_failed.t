#!/usr/bin/env perl
# ABSTRACT: A model turn the raid gives up fires plugin_llm_call_failed, once per plugin; a retried request, a cancel and a dying hook do not
use strict;
use warnings;
use Test2::V0;
use lib 't/lib';
use Test::Raider::Env qw( isolate_home );
isolate_home();
use IO::Async::Loop;
use Path::Tiny;
use Scalar::Util qw( refaddr );
use Langertha::Engine::OpenAI;
use Langertha::Plugin;
use Langertha::Raider;

# karr k204: core declares plugin_llm_call_failed and Langertha::Chat fires it
# (Langertha::Chat/FAILED CALLS); the raid loop calls the hooks itself and never
# did, so a failed model call was invisible to a raider's plugins.

plan skip_all => 'this Langertha throws no Langertha::Error (0.507 or later)'
  unless eval { require Langertha::Error; 1 };

{
  # As in t/97_raider_retry.t: a real OpenAI engine whose only override is the
  # HTTP round trip. `answers` is the script: [ $status, \@headers, $body ] per
  # request, a plain string for a request that fails without an answer, or
  # 'hang' for one that never completes; when it runs out the last entry
  # repeats.
  package FailEngine;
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
    return $self->_loop->new_future if !ref $answer && $answer eq 'hang';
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
  # The raider with the wait taken out.
  package FailRaider;
  use Moose;
  extends 'Langertha::Raider';
  sub _retry_delay_f { $_[1]->{engine}->async_loop->delay_future(after => 0) }
  sub _retry_jitter { 0 }
  __PACKAGE__->meta->make_immutable;
}

{
  # Records the three hooks of a model turn into `log`, shared by the plugins
  # of a test: [ $name, $hook, ... ]. `die_in` names a hook this plugin dies
  # in.
  package FailPlugin::Record;
  use Moose;
  use Future::AsyncAwait;
  use Scalar::Util qw( refaddr );
  extends 'Langertha::Plugin';
  has name   => (is => 'ro', default => 'p');
  has log    => (is => 'ro', default => sub { [] });
  has die_in => (is => 'ro', default => '');
  async sub plugin_before_llm_call {
    my ( $self, $conversation, $iteration ) = @_;
    push @{$self->log}, [ $self->name, 'before', $iteration ];
    return $conversation;
  }
  async sub plugin_after_llm_response {
    my ( $self, $data, $iteration, $call ) = @_;
    push @{$self->log}, [ $self->name, 'after', $iteration, $call ];
    die "after hook of ".$self->name." died\n" if $self->die_in eq 'after';
    return $data;
  }
  async sub plugin_llm_call_failed {
    my ( $self, $error, $iteration, $call ) = @_;
    push @{$self->log}, [ $self->name, 'failed', $iteration, $call, $error, refaddr $self->host ];
    die "failed hook of ".$self->name." died\n" if $self->die_in eq 'failed';
    return;
  }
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
    { error => { message => $message, type => $o{type} // 'server_error' } } ];
}

my @inline_tools = ({
  name => 'noop', description => 'no-op',
  input_schema => { type => 'object', properties => {} },
  code => sub { $_[0]->text_result('ok') },
});

# A raider over the scripted answers with the recording plugins @$plugins
# ([ name => %args ] each, one named 'p' by default); returns it with its
# engine and the shared log.
sub raider_for {
  my ( $answers, %args ) = @_;
  my $plugins = delete $args{record} // [ [ 'p' ] ];
  my $engine = FailEngine->new(api_key => 'x', answers => $answers);
  my @log;
  my $raider = FailRaider->new(
    engine                => $engine,
    no_session_embeddings => 1,
    tools                 => \@inline_tools,
    plugins               => [ map {
      my ( $name, %o ) = @$_;
      ( 'FailPlugin::Record', { name => $name, log => \@log, %o } )
    } @$plugins ],
    %args,
  );
  return ( $raider, $engine, \@log );
}

# Runs the raid under an alarm; returns the result, the error and the
# warnings.
sub raid_result {
  my ( $raider ) = @_;
  my ( $result, $err, @warnings );
  {
    local $@;
    local $SIG{__WARN__} = sub { push @warnings, $_[0] };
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
  return ( $result, $err, \@warnings );
}

# The hooks of the log as "name hook iteration" lines.
sub hooks { [ map { join ' ', @$_[ 0 .. 2 ] } @{ $_[0] } ] }

subtest 'a 400 ends the turn with plugin_llm_call_failed: the error, the iteration, the call' => sub {
  my ( $raider, $engine, $log ) = raider_for([ failure(400, 'bad request body', type => 'invalid_request_error') ]);
  my ( undef, $err ) = raid_result($raider);
  ok(ref $err && $err->isa('Langertha::Error'), 'the raid dies with the Langertha::Error');
  is(hooks($log), [ 'p before 1', 'p failed 1' ], 'before, then failed; no after');
  my ( undef, undef, $iteration, $call, $error ) = @{ $log->[1] };
  is(refaddr $error, refaddr $err, 'the hook gets the error the raid dies with, the same object');
  is($error->status, 400, 'with the status');
  is($iteration, 1, 'the iteration');
  is(ref $call, 'HASH', 'the call is a HashRef');
  ok(!$call->{stream}, 'not streamed');
  is($call->{attempts}, 1, 'one request');
  ok($call->{http_response} && $call->{http_response}->code == 400, 'the answer of the server is on it');
};

subtest 'a retryable error that is retried and then succeeds fires no plugin_llm_call_failed' => sub {
  my ( $raider, $engine, $log ) = raider_for([ failure(503, 'busy'), failure(503, 'busy'), $OK ]);
  my ( $result, $err ) = raid_result($raider);
  is($err, '', 'the raid does not die');
  is("$result", 'hello there', 'the answer');
  is($engine->requests, 3, 'three requests');
  is(hooks($log), [ 'p before 1', 'p after 1' ], 'the turn ends with plugin_after_llm_response alone');
  my $call = $log->[1][3];
  is(ref $call, 'HASH', 'which gets the call too');
  is($call->{attempts}, 3, 'the call says it took three requests');
  ok(!$call->{stream}, 'not streamed');
  is($call->{http_response}->code, 200, 'with the answer that was read');
};

subtest 'retries that are used up fire plugin_llm_call_failed once, with the last error' => sub {
  my ( $raider, $engine, $log ) = raider_for([ failure(503, 'still busy') ], max_retries => 2);
  my ( undef, $err ) = raid_result($raider);
  like("$err", qr/request failed: 503 .*still busy/, 'the raid dies with the last error');
  is($engine->requests, 3, 'the first attempt and two retries');
  is(hooks($log), [ 'p before 1', 'p failed 1' ], 'one failed hook, not one per request');
  my ( undef, undef, undef, $call, $error ) = @{ $log->[1] };
  is(refaddr $error, refaddr $err, 'the error the raid dies with');
  is($call->{attempts}, 3, 'the call says it took three requests');
  is($call->{http_response}->code, 503, 'the last answer');
};

subtest 'a request that fails without an answer: the transport text, no http_response' => sub {
  my ( $raider, $engine, $log ) = raider_for([ 'Connection refused' ]);
  my ( undef, $err ) = raid_result($raider);
  like("$err", qr/\AConnection refused/, 'the raid dies with the transport text');
  is(hooks($log), [ 'p before 1', 'p failed 1' ], 'failed');
  my ( undef, undef, $iteration, $call, $error ) = @{ $log->[1] };
  ok(!ref $error, 'the error is a plain string');
  like($error, qr/\AConnection refused/, 'the transport text');
  is($iteration, 1, 'the iteration');
  is($call->{attempts}, 1, 'one request');
  ok(!exists $call->{http_response}, 'no http_response: the server did not answer');
  is($raider->_end_reason, 'engine_error', 'end reason engine_error, as before');
};

subtest 'a transport failure on a retry carries no answer of an earlier request' => sub {
  my ( $raider, $engine, $log ) = raider_for([ failure(503, 'busy'), 'Connection reset' ]);
  my ( undef, $err ) = raid_result($raider);
  like("$err", qr/\AConnection reset/, 'the raid dies with the transport text');
  my $call = $log->[1][3];
  is($call->{attempts}, 2, 'two requests');
  ok(!exists $call->{http_response}, 'the 503 of the first request is not on the call');
};

subtest 'the second iteration: the hook gets its number' => sub {
  my $tool_call = [ 200, [], {
    id => 'r0', model => 'gpt-test',
    choices => [ { index => 0, finish_reason => 'tool_calls', message => { role => 'assistant', content => undef,
      tool_calls => [ { id => 'c1', type => 'function', function => { name => 'noop', arguments => '{}' } } ] } } ],
  } ];
  my ( $raider, $engine, $log ) = raider_for([ $tool_call, failure(400, 'no') ]);
  my ( undef, $err ) = raid_result($raider);
  like("$err", qr/request failed: 400 /, 'the raid dies');
  is(hooks($log), [ 'p before 1', 'p after 1', 'p before 2', 'p failed 2' ], 'iteration 2 failed');
};

subtest 'a cancel is not a failure: neither hook' => sub {
  my ( $raider, $engine, $log ) = raider_for([ 'hang' ]);
  $engine->async_loop->watch_time(after => 0.05, code => sub { $raider->cancel });
  my ( $result, $err ) = raid_result($raider);
  is($err, '', 'the raid does not die');
  ok($result && $result->is_cancelled, 'the result is cancelled');
  is(hooks($log), [ 'p before 1' ], 'the cancelled turn ends with neither hook');
};

subtest 'a cancel during the wait before a retry is not a failure either' => sub {
  my ( $raider, $engine, $log );
  ( $raider, $engine, $log ) = raider_for([ failure(503, 'busy'), $OK ],
    _on_retry => sub { $raider->cancel });
  my ( $result, $err ) = raid_result($raider);
  is($err, '', 'the raid does not die');
  ok($result && $result->is_cancelled, 'the result is cancelled');
  is($engine->requests, 1, 'no second request');
  is(hooks($log), [ 'p before 1' ], 'no failed hook for the request that was to be retried');
};

subtest 'a plugin dying in plugin_llm_call_failed does not mask the error; the next plugin is still told' => sub {
  my ( $raider, $engine, $log ) = raider_for([ failure(400, 'the real error') ],
    record => [ [ 'a', die_in => 'failed' ], [ 'b' ] ]);
  my ( undef, $err, $warnings ) = raid_result($raider);
  ok(ref $err && $err->isa('Langertha::Error'), 'the raid dies with the Langertha::Error');
  like("$err", qr/the real error/, 'the provider error, not the hook\'s');
  is(hooks($log), [ 'a before 1', 'b before 1', 'a failed 1', 'b failed 1' ], 'both plugins were told');
  is($warnings, [ "FailPlugin::Record died in plugin_llm_call_failed: failed hook of a died\n" ],
    'the dying hook is warned about');
};

subtest 'a dying hook does not mask a transport failure' => sub {
  my ( $raider, $engine, $log ) = raider_for([ 'Connection refused' ],
    record => [ [ 'a', die_in => 'failed' ] ]);
  my ( undef, $err, $warnings ) = raid_result($raider);
  like("$err", qr/\AConnection refused/, 'the raid dies with the transport text');
  is(scalar @$warnings, 1, 'one warning');
};

subtest 'a dying plugin_after_llm_response fails the turn: each plugin hears once' => sub {
  my ( $raider, $engine, $log ) = raider_for([ $OK ],
    record => [ [ 'a' ], [ 'b', die_in => 'after' ], [ 'c' ] ]);
  my ( undef, $err, $warnings ) = raid_result($raider);
  like("$err", qr/\Aafter hook of b died/, 'the raid dies with the hook\'s error');
  is(hooks($log), [ 'a before 1', 'b before 1', 'c before 1', 'a after 1', 'b after 1', 'b failed 1', 'c failed 1' ],
    'a, whose after-hook finished, is not told; b and c are');
  like($log->[-1][4], qr/\Aafter hook of b died/, 'with the error the raid dies with');
  is($log->[-1][3]{http_response}->code, 200, 'and the call, the answer on it');
  is($warnings, [], 'nothing to warn about');
};

subtest 'a subagent\'s raider fires it for the subagent\'s plugins' => sub {
  eval { require Langertha::Engine::Virtual; 1 }
    or skip_all 'needs Langertha::Engine::Virtual (Langertha 0.504 or later)';
  require Test::Raider::MockAI;
  my @log;
  {
    package FailApp;
    use Moose;
    extends 'Test::Raider::MockAI::App';
    has fail_log => (is => 'ro', required => 1);
    around run_plugins => sub {
      my ( $orig, $self, @args ) = @_;
      return ( $self->$orig(@args), 'FailPlugin::Record', { log => $self->fail_log } );
    };
    __PACKAGE__->meta->make_immutable;
  }
  delete @ENV{qw( ANTHROPIC_API_KEY OPENAI_API_KEY RAIDER_HALL_SOCKET RAIDER_PACK_DIRS )};
  my $app = FailApp->new(
    engine_name => 'openai',
    api_key     => 'mock',
    loadguard   => Langertha::Raider::Loadguard->new( env => { LOADGUARD_THROTTLE => 0 } ),
    root        => ''.Path::Tiny->tempdir->realpath,
    fail_log    => \@log,
    script      => [
      { tool_calls => [ [ agent => { description => 'd', prompt => 'p' } ] ] },
      { error => [ 400, 'bad request' ] },
      { text => 'went on' },
    ],
  );
  is(''.$app->run('go'), 'went on', 'the caller answers');
  my @failed = grep { $_->[1] eq 'failed' } @log;
  is(scalar @failed, 1, 'one failed hook');
  my ( undef, undef, $iteration, $call, $error, $host ) = @{ $failed[0] };
  isnt($host, refaddr $app->raider, 'on the plugin of the subagent\'s raider, not the caller\'s');
  is($iteration, 1, 'the subagent\'s first iteration');
  like("$error", qr/400/, 'the error');
  is($call->{attempts}, 1, 'the call');
};

done_testing;
