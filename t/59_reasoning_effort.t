#!/usr/bin/env perl
# ABSTRACT: Reasoning effort: --effort, reasoning_effort: in the config, effortLevel of the Claude settings, /effort, an engine without it, subagents; thinking blocks kept across a tool turn (k209)
use strict;
use warnings;
use utf8;
use Test2::V0;
use lib 't/lib';
use Test::Raider::Env qw( isolate_home clear_engine_env );
use Test::Raider::Util qw( buffer put );
isolate_home();
clear_engine_env();
BEGIN {
  eval { require Langertha::Engine::Virtual; 1 }
    or plan skip_all => 'needs Langertha::Engine::Virtual (Langertha 0.504 or later)';
}
use Future;
use HTTP::Response;
use JSON::MaybeXS ();
use Path::Tiny;
use YAML::PP ();
use Langertha::Engine::Anthropic;
use Langertha::Engine::Gemini;
use Langertha::Virtual::Rules qw( answer );
use Langertha::Raider;
use Langertha::Raider::CLI;
use Langertha::Raider::CLI::Commands;
use Langertha::Raider::CLI::Main;
use Langertha::Raider::CLI::Output;
use Langertha::Raider::Config;
use Langertha::Raider::EngineResolver;
use Langertha::Raider::Loadguard;

delete @ENV{qw( ANSI_COLORS_DISABLED RAIDER_HALL_SOCKET RAIDER_PACK_DIRS )};

# The rule-driven engine with core's reasoning role: it takes an effort and
# puts it on the request body, in-process. The plain Virtual engine takes
# none (supports('reasoning_effort') is false).
{
  package Test::Raider::Effort::Engine;
  use Moose;
  extends 'Langertha::Engine::Virtual';
  with 'Langertha::Role::ReasoningEffort';
  __PACKAGE__->meta->make_immutable;
}

# The resolver of the test application: engine 'mock' is the class above,
# or the one in $ENGINE_CLASS.
our $ENGINE_CLASS = 'Test::Raider::Effort::Engine';
{
  package Test::Raider::Effort::Resolver;
  use Moose;
  extends 'Langertha::Raider::EngineResolver';
  sub engine_class { $main::ENGINE_CLASS }
  __PACKAGE__->meta->make_immutable;
}
{
  package Test::Raider::Effort::App;
  use Moose;
  extends 'Langertha::Raider::CLI';
  sub engine_resolver_class { 'Test::Raider::Effort::Resolver' }
  __PACKAGE__->meta->make_immutable;
}
{
  package Test::Raider::Effort::Main;
  use Moose;
  extends 'Langertha::Raider::CLI::Main';
  sub app_class { 'Test::Raider::Effort::App' }
  __PACKAGE__->meta->make_immutable;
}

my @tmp;
sub project {
  my ( %files ) = @_;
  push @tmp, Path::Tiny->tempdir;
  my $root = $tmp[-1]->realpath;
  put( $root, $_, $files{$_} ) for keys %files;
  return $root;
}

sub yml { YAML::PP->new->dump_string( $_[0] ) }

# An application on the mock engine, and the events of its runs.
sub app {
  my ( %o ) = @_;
  my $root = delete $o{root} // project();
  my @events;
  my $app = Test::Raider::Effort::App->new(
    root           => "$root",
    engine         => 'mock',
    trace          => 0,
    loadguard      => Langertha::Raider::Loadguard->new( env => { LOADGUARD_THROTTLE => 0 } ),
    on_event       => sub { my ( $type, %p ) = @_; push @events, { type => $type, %p } },
    %o,
    engine_options => { fallback => answer('done'), langfuse_enabled => 0, %{ $o{engine_options} // {} } },
  );
  return ( $app, \@events, $root );
}

sub entry {
  my ( $report, $key ) = @_;
  return ( grep { $_->{key} eq $key } @{ $report->{values} } )[0];
}

# The reasoning_effort of the body of every request an engine sent.
sub sent_efforts { [ map { $_->{body}{reasoning_effort} } @{ $_[0]->requests } ] }

subtest 'resolver: the levels, flag over -o over the config, effort as the other name' => sub {
  my $class = 'Langertha::Raider::EngineResolver';
  is [ $class->effort_levels ], [qw( none minimal low medium high xhigh max auto )], 'the levels';
  ok $class->is_effort_level('xhigh'), 'a level';
  ok !$class->is_effort_level('ultra'), 'not a level';
  ok !$class->is_effort_level(undef), 'undef is none';

  my $resolver = sub {
    my ( $config, %args ) = @_;
    my $root = project( $config ? ( '.raider.yml' => yml($config) ) : () );
    return $class->new( config => Langertha::Raider::Config->new( root => "$root" ), engine => 'openai', %args );
  };
  is $resolver->()->reasoning_effort, '', 'nothing set: none';
  ok !$resolver->()->has_reasoning_effort, 'and has none';
  ok !exists { $resolver->()->engine_args }->{reasoning_effort}, 'no argument for the engine';

  my $file = { reasoning_effort => 'low', openai => { reasoning_effort => 'medium' } };
  is $resolver->($file)->reasoning_effort, 'medium', 'the engine section over the top level';
  is $resolver->( $file, engine_options => { reasoning_effort => 'high' } )->reasoning_effort, 'high', '-o over the config';
  my $flag = $resolver->( $file, engine_options => { reasoning_effort => 'high' }, reasoning_effort => 'max' );
  is $flag->reasoning_effort, 'max', 'the flag over -o';
  is { $flag->engine_args }->{reasoning_effort}, 'max', 'and that is what the engine gets';

  is $resolver->( { effort => 'low' } )->reasoning_effort, 'low', 'effort: is read too';
  is $resolver->( { effort => 'low', reasoning_effort => 'high' } )->reasoning_effort, 'high', 'reasoning_effort: wins over it';
  my %args = $resolver->( { effort => 'low' } )->engine_args;
  is [ grep { /effort/ } sort keys %args ], ['reasoning_effort'], 'the engine gets one name only';

  is $resolver->( $file, reasoning_effort => 'auto' )->reasoning_effort, '', 'auto on the flag: none, whatever the config says';
  is $resolver->( { reasoning_effort => 'auto' } )->reasoning_effort, '', 'auto in the config: none';
  is { $resolver->($file)->engine_args( reasoning_effort => '' ) }->{reasoning_effort}, undef, 'an empty one given to engine_args: none';
  is { $resolver->($file)->engine_args( reasoning_effort => 'xhigh' ) }->{reasoning_effort}, 'xhigh', 'one given to engine_args replaces it';

  like dies { $resolver->( { reasoning_effort => 'ultra' } )->reasoning_effort },
    qr/\AUnknown reasoning effort 'ultra' in the config file, reasoning_effort \(one of none, .*auto\)\n\z/, 'a config value that is no level dies';
  like dies { $resolver->( undef, engine_options => { effort => 9 } )->reasoning_effort },
    qr/\AUnknown reasoning effort '9' in -o effort /, 'so does one of -o, with its place';
  like dies { $resolver->( undef, reasoning_effort => 'ultra' ) }, qr/Unknown reasoning effort 'ultra'/, 'and the argument';
};

subtest 'resolver: an engine that takes none for its model is built without one' => sub {
  my $build = sub {
    my ( $engine, $model, $effort ) = @_;
    return Langertha::Raider::EngineResolver->new(
      config => Langertha::Raider::Config->new( root => ''.project() ),
      engine => $engine, model => $model, api_key => 'x', reasoning_effort => $effort,
    )->build_engine;
  };
  my $claude = $build->( anthropic => 'claude-sonnet-4-6', 'high' );
  is $claude->reasoning_effort, 'high', 'Anthropic gets it';
  is { $claude->reasoning_kwargs }->{output_config}, { effort => 'high' }, 'and sends it';

  my $gemini = $build->( gemini => 'gemini-2.5-flash', 'high' );
  ok !$gemini->has_reasoning_effort, 'Gemini 2.5 takes no effort level: built without';
  ok lives { $gemini->reasoning_kwargs }, 'so a request does not croak' or note $@;
  is $build->( gemini => 'gemini-3-pro', 'high' )->reasoning_effort, 'high', 'Gemini 3 gets it';
};

subtest 'application: the effort reaches the engine and every request of a raid' => sub {
  my ( $app, $events ) = app( reasoning_effort => 'high' );
  is $app->reasoning_effort, 'high', 'the level in force';
  is $app->_engine->reasoning_effort, 'high', 'on the engine';
  is $app->run_prompt('go')->{status}, 'completed', 'a run';
  is sent_efforts( $app->_engine ), ['high'], 'sent with the request';
  is [ map { $_->{reasoning_effort} } grep { $_->{type} eq 'run.started' } @$events ], ['high'], 'run.started names it';
  is $app->reasoning_effort_note, undef, 'nothing to say';

  ( $app, $events ) = app();
  is $app->reasoning_effort, '', 'none set';
  $app->run_prompt('go');
  ok !$app->_engine->has_reasoning_effort, 'the engine has none';
  ok !exists $app->_engine->requests->[0]{body}{reasoning_effort}, 'nothing sent';
  my ( $started ) = grep { $_->{type} eq 'run.started' } @$events;
  ok !exists $started->{reasoning_effort}, 'run.started has no field';

  like dies { app( reasoning_effort => 'ultra' ) }, qr/Unknown reasoning effort ultra \(one of none, /, 'no level: croaks at construction';
};

subtest 'application: flag over -o over the config over the Claude settings' => sub {
  my $claude = sub {
    my ( %more ) = @_;
    return project( 'CLAUDE.md' => "Project.\n", '.claude/settings.json' => '{"effortLevel":"low"}', %more );
  };
  my ( $app ) = app( root => $claude->() );
  is $app->reasoning_effort, 'low', 'effortLevel of the Claude settings';
  is $app->_engine->reasoning_effort, 'low', 'on the engine';
  like entry( $app->explain_config, 'reasoning_effort' ),
    { value => 'low', source => '.claude/settings.json effortLevel', applies_to => 'engine' }, 'explained';
  ok !( grep { $_->{key} eq 'effortLevel' } @{ $app->context->settings->ignored } ), 'not listed as unused';

  ( $app ) = app( root => $claude->( '.claude/settings.local.json' => '{"effortLevel":"medium"}' ) );
  is $app->reasoning_effort, 'medium', 'a later settings file wins';
  ( $app ) = app( root => project( 'CLAUDE.md' => "x\n", '.claude/settings.json' => '{"effortLevel":"ultra"}' ) );
  is $app->reasoning_effort, '', 'a value there that is no level is ignored';
  ( $app ) = app( root => project( '.raider/config.yml' => "model: m\n", '.claude/settings.json' => '{"effortLevel":"low"}' ) );
  is $app->reasoning_effort, '', 'not read outside the Claude layout';

  my $both = sub { $claude->( '.raider/config.yml' => yml( { claude => 1, reasoning_effort => 'medium' } ) ) };
  ( $app ) = app( root => $both->() );
  is $app->reasoning_effort, 'medium', 'the config over the Claude settings';
  like entry( $app->explain_config, 'reasoning_effort' ), { value => 'medium', source => '.raider/config.yml' }, 'explained';

  ( $app ) = app( root => $both->(), engine_options => { reasoning_effort => 'high' } );
  is $app->reasoning_effort, 'high', '-o over the config';
  like entry( $app->explain_config, 'reasoning_effort' ),
    { value => 'high', source => '-o reasoning_effort', shadowed => ['.raider/config.yml'] }, 'explained, the config shadowed';

  ( $app ) = app( root => $both->(), engine_options => { reasoning_effort => 'high' }, reasoning_effort => 'xhigh' );
  is $app->reasoning_effort, 'xhigh', 'the flag over all of them';
  is $app->_engine->reasoning_effort, 'xhigh', 'on the engine';
  my $e = entry( $app->explain_config, 'reasoning_effort' );
  like $e, { value => 'xhigh', source => '--effort', shadowed => [ '-o reasoning_effort', '.raider/config.yml' ] }, 'explained';
  is scalar( grep { $_->{key} =~ /effort/ } @{ $app->explain_config->{values} } ), 1, 'listed once';

  ( $app ) = app( root => $both->(), reasoning_effort => 'auto' );
  is $app->reasoning_effort, '', '--effort auto: none, whatever the files say';
  ok !$app->_engine->has_reasoning_effort, 'the engine has none';

  ( $app ) = app();
  is entry( $app->explain_config, 'reasoning_effort' ), undef, 'no entry when nothing sets one';
};

subtest 'set_reasoning_effort: from the next run on, never inside one' => sub {
  my ( $app, $events ) = app( reasoning_effort => 'low' );
  $app->run_prompt('one');
  my $first = $app->_engine;
  $app->set_reasoning_effort('high');
  is $app->reasoning_effort, 'high', 'the level in force, over the flag';
  ref_is $app->_engine, $first, 'the engine stays until a run begins';
  is $first->reasoning_effort, 'low', 'with its level';
  like entry( $app->explain_config, 'reasoning_effort' ), { value => 'high', source => '/effort', shadowed => ['--effort'] }, 'explained';

  $app->run_prompt('two');
  ref_is_not $app->_engine, $first, 'a new engine for the next run';
  is $app->_engine->reasoning_effort, 'high', 'with the new level';
  ref_is $app->raider->active_engine, $app->_engine, 'the raider runs on it';
  is sent_efforts($first), ['low'], 'the first run sent low';
  is sent_efforts( $app->_engine ), ['high'], 'the second high';
  is [ map { $_->{reasoning_effort} } grep { $_->{type} eq 'run.started' } @$events ], [ 'low', 'high' ], 'run.started of both';

  my $second = $app->_engine;
  $app->run_prompt('three');
  ref_is $app->_engine, $second, 'an unchanged level keeps the engine';

  $app->set_reasoning_effort('auto');
  is $app->reasoning_effort, '', 'auto: none';
  $app->run_prompt('four');
  ok !$app->_engine->has_reasoning_effort, 'the next engine has none';
  ok !exists $app->_engine->requests->[0]{body}{reasoning_effort}, 'and sends none';

  like dies { $app->set_reasoning_effort('ultra') }, qr/Unknown reasoning effort ultra/, 'no level: croaks';
  is $app->reasoning_effort, '', 'and changes nothing';

  # The level a run began with holds while it runs: a change made inside it
  # (here when the run's first event passes) reaches the engine with the next run.
  my ( $in_run, $running );
  ( $app ) = app( reasoning_effort => 'low', on_event => sub {
    return unless $_[0] eq 'message' && !$in_run++;
    $running->set_reasoning_effort('max');
  } );
  $running = $app;
  my $engine = $app->_engine;
  $app->run_prompt('go');
  ok $in_run, 'changed inside the run';
  ref_is $app->_engine, $engine, 'the engine of the run stayed';
  is sent_efforts($engine), ['low'], 'and sent the level the run began with';
  $app->run_prompt('next');
  is sent_efforts( $app->_engine ), ['max'], 'the next run has the new one';
};

subtest 'an engine that takes no reasoning effort: said, not fatal' => sub {
  local $ENGINE_CLASS = 'Langertha::Engine::Virtual';
  my ( $app ) = app( reasoning_effort => 'high' );
  is $app->reasoning_effort, 'high', 'the level is set';
  like $app->reasoning_effort_note, qr/\Aengine mock.* takes no reasoning effort: 'high' is not sent\z/, 'the note';
  is $app->run_prompt('go')->{status}, 'completed', 'the run goes on';
  ok !exists $app->_engine->requests->[0]{body}{reasoning_effort}, 'nothing sent';

  ( $app ) = app();
  is $app->reasoning_effort_note, undef, 'no note without a level';
};

subtest 'a level the model does not take: said where Langertha drops it' => sub {
  my $anthropic = sub {
    return Langertha::Raider::CLI->new( root => ''.project(), engine => 'anthropic', api_key => 'x',
      model => 'claude-sonnet-4-6', trace => 0, reasoning_effort => $_[0] );
  };
  is $anthropic->('high')->reasoning_effort_note, undef, 'high: taken';
  like $anthropic->('xhigh')->reasoning_effort_note,
    qr/\Aengine anthropic, model claude-sonnet-4-6 does not take reasoning effort 'xhigh': it is not sent\z/, 'xhigh on Claude 4.6';
  like $anthropic->('none')->reasoning_effort_note, qr/does not take reasoning effort 'none'/, 'none on Claude';
};

subtest 'a subagent inherits the level' => sub {
  my ( $app ) = app( reasoning_effort => 'high' );
  my $sub = $app->build_subagent_engine( mcp_servers => [] );
  is $sub->reasoning_effort, 'high', 'its engine has the caller\'s level';
  is $app->build_subagent_engine( mcp_servers => [], model => 'other-model' )->reasoning_effort, 'high', 'also with a model of its own';
  $app->set_reasoning_effort('low');
  is $app->build_subagent_engine( mcp_servers => [] )->reasoning_effort, 'low', 'the level in force when it is built';
  ( $app ) = app();
  ok !$app->build_subagent_engine( mcp_servers => [] )->has_reasoning_effort, 'none without a level';

  # An agent file's effort is not acted on (ADR 0027): it stays a key raider does not use.
  my $root = project( 'CLAUDE.md' => "x\n",
    '.claude/agents/deep.md' => "---\nname: deep\ndescription: Thinks.\neffort: max\n---\nBODY\n" );
  ( $app ) = app( root => $root, reasoning_effort => 'low' );
  my ( $agent ) = grep { $_->{name} eq 'deep' } @{ $app->explain_config->{agents} };
  ok $agent, 'the agent is there';
  is $app->build_subagent_engine( mcp_servers => [] )->reasoning_effort, 'low', 'and gets the caller\'s level';
};

# The command line.
sub main_run {
  my ( @argv ) = @_;
  my ( $out, $read_out ) = buffer();
  my ( $err, $read_err ) = buffer();
  open my $in, '<', \( my $stdin = '' ) or die $!;
  local $ENV{ANSI_COLORS_DISABLED};
  my $exit = Test::Raider::Effort::Main->new(
    output => Langertha::Raider::CLI::Output->new( out => $out, color => 0 ),
    err    => $err,
    in     => $in,
  )->run(@argv);
  return ( $exit, $read_out->(), $read_err->() );
}

subtest '--effort on the command line' => sub {
  my $main = Test::Raider::Effort::Main->new;
  my ( $opt ) = $main->parse_options( '--effort', 'high', 'go' );
  is $opt->{effort}, 'high', 'parsed';
  is { $main->app_args($opt) }->{reasoning_effort}, 'high', 'handed to the application';
  ok !exists { $main->app_args( ( $main->parse_options('go') )[0] ) }->{reasoning_effort}, 'not without the flag';
  like $main->usage, qr/^\s+--effort LEVEL\s/m, 'in the usage';

  my $root = project( '.raider/config.yml' => yml( { reasoning_effort => 'low' } ) );
  my @base = ( '-r', "$root", '-e', 'mock', '-o', 'rules_file='.put( $root, 'rules.yml', "fallback: { answer: fine }\n" ),
    '--no-trace', '--no-session' );

  my ( $exit, $out, $err ) = main_run( @base, '--effort', 'ultra', '-p', 'go' );
  is $exit, 2, 'no level: a usage error';
  like $err, qr/\A--effort: unknown level 'ultra' \(one of none, minimal, low, medium, high, xhigh, max, auto\)\n/, 'said';

  ( $exit, $out, $err ) = main_run( @base, '--effort', 'high', 'config', 'explain' );
  is $exit, 0, 'config explain';
  like $out, qr/^\s*reasoning_effort\b.*\bhigh\b.*--effort/m, 'lists the level and the flag' or note $out;
  unlike $err, qr/reasoning effort/, 'no warning for an engine that takes it';

  ( $exit, $out, $err ) = main_run( @base, '--stream-json', '--effort', 'high', '-p', 'go' );
  is $exit, 0, 'a run with --effort';
  my ( $started ) = grep { $_->{type} eq 'run.started' } map { JSON::MaybeXS->new->decode($_) } split /\n/, $out;
  is $started->{reasoning_effort}, 'high', 'the machine stream names it in run.started';
  ( $exit, $out ) = main_run( @base, '--stream-json', '-p', 'go' );
  ( $started ) = grep { $_->{type} eq 'run.started' } map { JSON::MaybeXS->new->decode($_) } split /\n/, $out;
  is $started->{reasoning_effort}, 'low', 'without the flag: the config';

  my $bad = project( '.raider/config.yml' => yml( { reasoning_effort => 'ultra' } ) );
  ( $exit, $out, $err ) = main_run( '-r', "$bad", '-e', 'mock', '--no-trace', '--no-session', '-p', 'go' );
  is $exit, 3, 'a config value that is no level: a configuration error';
  like $err, qr/Unknown reasoning effort 'ultra' in the config file, reasoning_effort/, 'said';

  local $ENGINE_CLASS = 'Langertha::Engine::Virtual';
  ( $exit, $out, $err ) = main_run( @base, '--effort', 'high', '-p', 'go' );
  is $exit, 0, 'an engine that takes none: the run goes on';
  like $out, qr/fine/, 'and answers';
  is scalar( () = $err =~ /takes no reasoning effort/g ), 1, 'said once';
  like $err, qr/^warning: engine mock.* takes no reasoning effort: 'high' is not sent$/m, 'as a warning';
};

subtest '/effort in the REPL' => sub {
  my ( $app ) = app( reasoning_effort => 'low' );
  my ( $fh, $read ) = buffer();
  my $cmds = Langertha::Raider::CLI::Commands->new( app => $app,
    output => Langertha::Raider::CLI::Output->new( out => $fh, color => 0 ) );
  my $seen = '';
  my $out = sub { my $all = $read->(); my $new = substr( $all, length $seen ); $seen = $all; return $new };

  is $cmds->command_method('effort'), 'cmd_effort', 'a built-in';
  is $cmds->dispatch('/effort'), 1, 'handled, nothing goes to the model';
  is $out->(), "reasoning effort: low\n", 'no argument: the level in force';

  $app->run_prompt('one');
  my $first = $app->_engine;
  $cmds->dispatch('/effort high');
  is $out->(), "reasoning effort: low -> high (from the next prompt on)\n", 'set';
  is $app->reasoning_effort, 'high', 'in force';
  ref_is $app->_engine, $first, 'no engine built by the command';
  $app->run_prompt('two');
  is sent_efforts( $app->_engine ), ['high'], 'the next prompt runs with it';

  $cmds->dispatch('/effort ultra');
  like $out->(), qr/\Aerror: usage: \/effort \[LEVEL\] \(none, minimal, low, medium, high, xhigh, max, auto\)\n\z/, 'no level: an error';
  is $app->reasoning_effort, 'high', 'nothing changed';

  $cmds->dispatch('/effort auto');
  is $out->(), "reasoning effort: high -> auto (from the next prompt on)\n", 'auto';
  $cmds->dispatch('/effort');
  is $out->(), "reasoning effort: auto\n", 'shown as auto';
  ok !$app->config->file->exists, 'nothing is saved';

  $cmds->cmd_help;
  like $out->(), qr{^  /effort \[LEVEL\]\s}m, 'in /help';

  local $ENGINE_CLASS = 'Langertha::Engine::Virtual';
  ( $app ) = app();
  $cmds = Langertha::Raider::CLI::Commands->new( app => $app,
    output => Langertha::Raider::CLI::Output->new( out => $fh, color => 0 ) );
  $cmds->dispatch('/effort high');
  like $out->(), qr/\Areasoning effort: auto -> high \(from the next prompt on\)\nnote: engine mock.* takes no reasoning effort: 'high' is not sent\n\z/,
    'an engine that takes none: said with the command';
};

# Thinking blocks and tool turns: the assistant turn goes back as the
# provider sent it, the thinking block with its signature in front of the
# tool call, and the effort is on both requests of the raid.
{
  package Test::Raider::Effort::MCP;
  use Moose;
  use Future;
  sub list_tools { return Future->done([ { name => 'echo', description => 'Echo.', inputSchema => { type => 'object', properties => { v => { type => 'string' } } } } ]) }
  sub call_tool  { return Future->done({ content => [ { type => 'text', text => 'echo:'.$_[2]{v} } ] }) }
  __PACKAGE__->meta->make_immutable;
}
{
  package Test::Raider::Effort::Claude;
  use Moose;
  extends 'Langertha::Engine::Anthropic';
  has replies => ( is => 'ro', required => 1 );
  has sent    => ( is => 'ro', default => sub { [] } );
  sub async_request_f {
    my ( $self, $request ) = @_;
    my $json = JSON::MaybeXS->new( utf8 => 1, canonical => 1 );
    push @{ $self->sent }, $json->decode( $request->content );
    my $reply = shift @{ $self->replies } or die 'no reply left';
    return Future->done( HTTP::Response->new( 200, 'OK', [ 'Content-Type' => 'application/json' ], $json->encode($reply) ) );
  }
  __PACKAGE__->meta->make_immutable;
}

subtest 'a raid keeps the thinking blocks across a tool turn, and its effort' => sub {
  my @turn = (
    { type => 'thinking', thinking => 'The file first.', signature => 'SIG-1==' },
    { type => 'redacted_thinking', data => 'OPAQUE' },
    { type => 'text', text => 'Looking.' },
    { type => 'tool_use', id => 'toolu_1', name => 'echo', input => { v => 'a' } },
  );
  my %reply = ( id => 'msg_1', type => 'message', role => 'assistant', model => 'claude-sonnet-4-6',
    usage => { input_tokens => 1, output_tokens => 1 } );
  my $engine = Test::Raider::Effort::Claude->new(
    api_key          => 'x',
    model            => 'claude-sonnet-4-6',
    reasoning_effort => 'high',
    langfuse_enabled => 0,
    mcp_servers      => [ Test::Raider::Effort::MCP->new ],
    replies          => [
      { %reply, stop_reason => 'tool_use', content => [@turn] },
      { %reply, id => 'msg_2', stop_reason => 'end_turn', content => [ { type => 'text', text => 'Done.' } ] },
    ],
  );
  my $raider = Langertha::Raider->new( engine => $engine, mission => 'M', no_session_embeddings => 1 );
  my $result = $raider->raid('go');
  is "$result", 'Done.', 'the raid answers';
  is scalar @{ $engine->sent }, 2, 'two requests';
  my ( $first, $second ) = @{ $engine->sent };
  is [ map { $_->{output_config} } $first, $second ], [ ( { effort => 'high' } ) x 2 ], 'the same effort on both';
  is [ map { $_->{thinking} } $first, $second ], [ ( { type => 'adaptive' } ) x 2 ], 'thinking on in the tool turn too';
  my ( $echo ) = grep { $_->{role} eq 'assistant' } @{ $second->{messages} };
  is $echo->{content}, \@turn, 'the assistant turn goes back unchanged: thinking, signature, order';
  my $after = $second->{messages}[-1];
  is $after->{role}, 'user', 'then the tool result';
  like $after->{content}[0], { type => 'tool_result', tool_use_id => 'toolu_1' }, 'for that call';
};

done_testing;
