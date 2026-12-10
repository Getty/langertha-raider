#!/usr/bin/env perl
# ABSTRACT: Prompt caching: on by default for the Anthropic engine, off for the shims and the other wires, prompt_cache / prompt_cache_ttl, the breakpoint on the last tool, a stable tools array, subagents, switch_engine (k206)
use strict;
use warnings;
use utf8;
use Test2::V0;
use lib 't/lib';
use Test::Raider::Env qw( isolate_home clear_engine_env );
use Test::Raider::Util qw( put );
isolate_home();
clear_engine_env();
use Future;
use HTTP::Response;
use JSON::MaybeXS ();
use Path::Tiny;
use YAML::PP ();
use Langertha::Engine::Anthropic;
use Langertha::Engine::MiniMaxAnthropic;
use Langertha::Engine::OpenAI;
use Langertha::Raider;
use Langertha::Raider::CLI;
use Langertha::Raider::Config;
use Langertha::Raider::EngineResolver;

my $JSON = JSON::MaybeXS->new( utf8 => 1, canonical => 1 );

# Two tools, always the same hashes: what an MCP server hands every raid.
my @TOOLS = (
  { name => 'echo', description => 'Echo.', inputSchema => { type => 'object', properties => { v => { type => 'string' }, a => { type => 'string' } } } },
  { name => 'noop', description => 'Nothing.', inputSchema => { type => 'object', properties => {} } },
);
{
  package Test::Raider::Cache::MCP;
  use Moose;
  use Future;
  sub list_tools { return Future->done( \@TOOLS ) }
  sub call_tool  { return Future->done({ content => [ { type => 'text', text => 'ok' } ] }) }
  __PACKAGE__->meta->make_immutable;
}

# The real engines with the transport cut off: every request body is kept
# and answered from a list.
{
  package Test::Raider::Cache::Transport;
  use Moose::Role;
  has replies => ( is => 'ro', default => sub { [] } );
  has sent    => ( is => 'ro', default => sub { [] } );
  sub async_request_f {
    my ( $self, $request ) = @_;
    push @{ $self->sent }, $JSON->decode( $request->content );
    my $reply = shift @{ $self->replies } or die 'no reply left';
    return Future->done( HTTP::Response->new( 200, 'OK', [ 'Content-Type' => 'application/json' ], $JSON->encode($reply) ) );
  }
}
{
  package Test::Raider::Cache::Claude;
  use Moose;
  extends 'Langertha::Engine::Anthropic';
  with 'Test::Raider::Cache::Transport';
  __PACKAGE__->meta->make_immutable;
}
{
  # Anthropic's own class, for a model whose wire takes no cache_control.
  package Test::Raider::Cache::ClaudeNoCache;
  use Moose;
  extends 'Test::Raider::Cache::Claude';
  around engine_capabilities => sub {
    my ( $orig, $self, @rest ) = @_;
    my $caps = $self->$orig(@rest);
    delete $caps->{prompt_cache};
    return $caps;
  };
  __PACKAGE__->meta->make_immutable;
}
{
  package Test::Raider::Cache::Shim;
  use Moose;
  extends 'Langertha::Engine::MiniMaxAnthropic';
  with 'Test::Raider::Cache::Transport';
  __PACKAGE__->meta->make_immutable;
}
{
  package Test::Raider::Cache::GPT;
  use Moose;
  extends 'Langertha::Engine::OpenAI';
  with 'Test::Raider::Cache::Transport';
  __PACKAGE__->meta->make_immutable;
}

our $ENGINE_CLASS = 'Test::Raider::Cache::Claude';
{
  package Test::Raider::Cache::Resolver;
  use Moose;
  extends 'Langertha::Raider::EngineResolver';
  sub engine_class { $main::ENGINE_CLASS }
  __PACKAGE__->meta->make_immutable;
}
{
  package Test::Raider::Cache::App;
  use Moose;
  extends 'Langertha::Raider::CLI';
  sub engine_resolver_class { 'Test::Raider::Cache::Resolver' }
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

# Replies of the Anthropic wire: one tool turn, then the answer.
my %MSG = ( type => 'message', role => 'assistant', model => 'claude-sonnet-4-6',
  usage => { input_tokens => 1, output_tokens => 1 } );
sub claude_tool { return { %MSG, id => 'msg_t', stop_reason => 'tool_use',
  content => [ { type => 'tool_use', id => 'toolu_1', name => 'echo', input => { v => 'a' } } ] } }
sub claude_done { return { %MSG, id => 'msg_d', stop_reason => 'end_turn', content => [ { type => 'text', text => 'Done.' } ] } }
sub gpt_done { return { id => 'c1', object => 'chat.completion', model => 'gpt-4o-mini',
  choices => [ { index => 0, finish_reason => 'stop', message => { role => 'assistant', content => 'Done.' } } ],
  usage => { prompt_tokens => 1, completion_tokens => 1, total_tokens => 2 } } }

# An engine as raider builds it: the resolver's class and arguments.
sub engine {
  my ( $class, %o ) = @_;
  local $ENGINE_CLASS = $class;
  my $root = project( $o{config} ? ( '.raider.yml' => yml( $o{config} ) ) : () );
  my $resolver = Test::Raider::Cache::Resolver->new(
    config         => Langertha::Raider::Config->new( root => "$root" ),
    engine         => $o{engine} // 'anthropic',
    model          => $o{model} // 'claude-sonnet-4-6',
    api_key        => 'x',
    engine_options => $o{options} // {},
  );
  return $resolver->build_engine(
    mcp_servers      => [ Test::Raider::Cache::MCP->new ],
    langfuse_enabled => 0,
    replies          => $o{replies} // [ claude_done() ],
    ( $o{url} ? ( url => $o{url} ) : () ),
  );
}

sub raider { Langertha::Raider->new( engine => $_[0], mission => 'M', no_session_embeddings => 1, @_[ 1 .. $#_ ] ) }

# One raid on an engine built by the resolver; the first request body.
sub first_body {
  my ( $class, %o ) = @_;
  my $engine = engine( $class, %o );
  is ''.raider($engine)->raid('go'), 'Done.', 'the raid answers';
  return $engine->sent->[0];
}

sub tool_marks { [ map { $_->{cache_control} } @{ $_[0]{tools} } ] }

subtest 'the Anthropic engine: on by default, top level and last tool' => sub {
  my $body = first_body('Test::Raider::Cache::Claude');
  is $body->{cache_control}, { type => 'ephemeral' }, 'the automatic breakpoint, no ttl';
  is tool_marks($body), [ undef, { type => 'ephemeral' } ], 'a breakpoint on the last tool only';
  is [ map { $_->{name} } @{ $body->{tools} } ], [qw( echo noop )], 'the tools in their order';
  ok !grep( { exists $_->{cache_control} } @TOOLS ), 'the tool definitions themselves are left alone';
};

subtest 'an OpenAI engine is sent nothing' => sub {
  my $body = first_body( 'Test::Raider::Cache::GPT', engine => 'openai', model => 'gpt-4o-mini', replies => [ gpt_done() ] );
  is scalar @{ $body->{tools} }, 2, 'the tools are there';
  unlike $JSON->encode($body), qr/cache_control/, 'no cache_control anywhere';
  $body = first_body( 'Test::Raider::Cache::GPT', engine => 'openai', model => 'gpt-4o-mini', replies => [ gpt_done() ],
    options => { prompt_cache => 'on' } );
  unlike $JSON->encode($body), qr/cache_control/, 'nor when it is switched on: that wire has no such field';
};

subtest 'an Anthropic-compatible shim: off by default, on when configured' => sub {
  my $body = first_body( 'Test::Raider::Cache::Shim', engine => 'minimax', model => 'MiniMax-M2' );
  unlike $JSON->encode($body), qr/cache_control/, 'nothing by default';
  $body = first_body( 'Test::Raider::Cache::Shim', engine => 'minimax', model => 'MiniMax-M2', options => { prompt_cache => 'on' } );
  is $body->{cache_control}, { type => 'ephemeral' }, '-o prompt_cache=on: the top level';
  is tool_marks($body), [ undef, { type => 'ephemeral' } ], 'and the last tool';
  $body = first_body( 'Test::Raider::Cache::Shim', engine => 'minimax', model => 'MiniMax-M2', config => { prompt_cache => 'true' } );
  is $body->{cache_control}, { type => 'ephemeral' }, 'prompt_cache: in the config file';
};

subtest 'switched off' => sub {
  for my $case ( [ '-o prompt_cache=off' => options => { prompt_cache => 'off' } ],
    [ '-o prompt_cache=0' => options => { prompt_cache => 0 } ],
    [ 'prompt_cache: false in the config file' => config => { prompt_cache => 'false' } ],
    [ 'the engine section of the config file' => config => { prompt_cache => 'on', anthropic => { prompt_cache => 'off' } } ] ) {
    my ( $name, @how ) = @$case;
    unlike $JSON->encode( first_body( 'Test::Raider::Cache::Claude', @how ) ), qr/cache_control/, $name;
  }
  my $body = first_body( 'Test::Raider::Cache::Claude', config => { prompt_cache => 'off' }, options => { prompt_cache => 'on' } );
  is $body->{cache_control}, { type => 'ephemeral' }, '-o over the config file';
  unlike $JSON->encode( first_body( 'Test::Raider::Cache::Claude', options => { prompt_cache => 'off', prompt_cache_ttl => '1h' } ) ),
    qr/cache_control/, 'a ttl alone switches nothing on';
};

subtest 'the ttl passes through' => sub {
  my $body = first_body( 'Test::Raider::Cache::Claude', options => { prompt_cache_ttl => '1h' } );
  is $body->{cache_control}, { type => 'ephemeral', ttl => '1h' }, 'top level';
  is tool_marks($body), [ undef, { type => 'ephemeral', ttl => '1h' } ], 'last tool';
  $body = first_body( 'Test::Raider::Cache::Claude', config => { prompt_cache_ttl => '5m' } );
  is $body->{cache_control}, { type => 'ephemeral', ttl => '5m' }, 'from the config file';
};

subtest 'a value that is none dies, naming the place' => sub {
  like dies { engine( 'Test::Raider::Cache::Claude', options => { prompt_cache => 'maybe' } ) },
    qr/prompt_cache in -o prompt_cache: 'maybe' is not a boolean/, 'prompt_cache';
  like dies { engine( 'Test::Raider::Cache::Claude', config => { prompt_cache_ttl => '2h' } ) },
    qr/Unknown prompt_cache_ttl '2h' in the config file, prompt_cache_ttl \(one of 5m, 1h\)/, 'prompt_cache_ttl';
};

subtest 'a model whose wire takes no cache_control: left out by default, sent when configured' => sub {
  my $engine = engine('Test::Raider::Cache::ClaudeNoCache');
  ok !$engine->prompt_cache, 'built without';
  $engine = engine( 'Test::Raider::Cache::ClaudeNoCache', options => { prompt_cache => 'on' } );
  ok $engine->prompt_cache, 'a configured one is passed as it is';
};

subtest 'the tools array is the same bytes in every request of a session' => sub {
  my $engine = engine( 'Test::Raider::Cache::Claude',
    replies => [ claude_tool(), claude_done(), claude_tool(), claude_done() ] );
  my $raider = raider($engine);
  is ''.$raider->raid('go'), 'Done.', 'the first raid';
  is ''.$raider->raid('again'), 'Done.', 'the second raid';
  my @sent = @{ $engine->sent };
  is scalar @sent, 4, 'two requests each';
  my @tools = map { $JSON->encode( $_->{tools} ) } @sent;
  is $tools[1], $tools[0], 'two iterations of one raid';
  is [ @tools[ 2, 3 ] ], [ ( $tools[0] ) x 2 ], 'and the next raid';
  like $tools[0], qr/"cache_control"/, 'with the breakpoint in them';
  is [ map { $_->{system} } @sent ], [ ( $sent[0]{system} ) x 4 ], 'the system prompt too';
  is [ map { $_->{cache_control} } @sent ], [ ( { type => 'ephemeral' } ) x 4 ], 'and the top level on every request';
};

subtest 'switch_engine: no cache_control goes to another wire' => sub {
  my $claude = engine( 'Test::Raider::Cache::Claude', replies => [ claude_done(), claude_done() ] );
  my $gpt = engine( 'Test::Raider::Cache::GPT', engine => 'openai', model => 'gpt-4o-mini', replies => [ gpt_done() ] );
  my $raider = raider( $claude, engine_catalog => { other => { engine => $gpt } } );
  $raider->raid('go');
  is tool_marks( $claude->sent->[0] ), [ undef, { type => 'ephemeral' } ], 'first on Claude, marked';
  $raider->switch_engine('other');
  is ''.$raider->raid('go on'), 'Done.', 'a raid on the other engine';
  unlike $JSON->encode( $gpt->sent->[0] ), qr/cache_control/, 'nothing of it in that request';
  $raider->reset_engine;
  $raider->raid('back');
  is tool_marks( $claude->sent->[1] ), [ undef, { type => 'ephemeral' } ], 'and marked again back on Claude';
  ok !grep( { exists $_->{cache_control} } @TOOLS ), 'the tool definitions are still unmarked';
};

subtest 'a tool that brings its own cache_control keeps it' => sub {
  local $TOOLS[-1] = { %{ $TOOLS[-1] }, cache_control => { type => 'ephemeral', ttl => '1h' } };
  my $engine = Test::Raider::Cache::Claude->new( api_key => 'x', model => 'claude-sonnet-4-6', prompt_cache => 1,
    langfuse_enabled => 0, mcp_servers => [], replies => [ claude_done() ] );
  # format_tools drops what the MCP definition carries, so the tool comes formatted.
  my $formatted = raider($engine)->_format_tools( $engine, [] );
  is $formatted, [], 'no tools: nothing to mark';
  no warnings qw( redefine once );
  local *Test::Raider::Cache::Claude::format_tools = sub { [ { name => 'x', input_schema => {}, cache_control => { type => 'ephemeral', ttl => '1h' } } ] };
  is raider($engine)->_format_tools( $engine, [] )->[0]{cache_control}, { type => 'ephemeral', ttl => '1h' }, 'left as it came';
};

sub app {
  my ( %o ) = @_;
  my $class = delete $o{class} // 'Test::Raider::Cache::App';
  return $class->new( root => ''.( delete $o{root} // project() ), engine => 'anthropic', api_key => 'x', trace => 0, %o );
}

sub entry {
  my ( $report, $key ) = @_;
  return ( grep { $_->{key} eq $key } @{ $report->{values} } )[0];
}

subtest 'a subagent\'s engine gets it' => sub {
  my $sub = app()->build_subagent_engine( mcp_servers => [] );
  ok $sub->prompt_cache, 'on like the main engine';
  is { $sub->prompt_cache_kwargs }, { cache_control => { type => 'ephemeral' } }, 'and it sends the field';
  ok app()->build_subagent_engine( mcp_servers => [], model => 'claude-haiku-4-5' )->prompt_cache, 'also with a model of its own';
  $sub = app( engine_options => { prompt_cache_ttl => '1h' } )->build_subagent_engine( mcp_servers => [] );
  is $sub->prompt_cache_ttl, '1h', 'with the ttl';
  ok !app( engine_options => { prompt_cache => 'off' } )->build_subagent_engine( mcp_servers => [] )->prompt_cache, 'off when it is off';
};

subtest 'the application says what is in force, config explain where it came from' => sub {
  is app()->prompt_cache, 'on', 'on for the anthropic engine';
  is app( engine_options => { prompt_cache_ttl => '1h' } )->prompt_cache, '1h', 'the ttl when one is set';
  is app( engine_options => { prompt_cache => 'off' } )->prompt_cache, '', 'empty when off';
  my $plain = sub { Langertha::Raider::CLI->new( root => ''.project(@_), api_key => 'x', trace => 0, engine => 'openai' ) };
  is $plain->()->prompt_cache, '', 'off for the openai engine';

  my $e = entry( Langertha::Raider::CLI->new( root => ''.project(), api_key => 'x', trace => 0, engine => 'anthropic' )->explain_config, 'prompt_cache' );
  is [ @$e{qw( value source applies_to )} ], [ 'on', 'default', 'engine' ], 'anthropic: on by default';
  $e = entry( $plain->()->explain_config, 'prompt_cache' );
  is [ @$e{qw( value source )} ], [ 'off', 'default' ], 'openai: off by default';
  my $root = project( '.raider.yml' => yml({ prompt_cache => 'off', prompt_cache_ttl => '1h' }) );
  my $report = app( root => $root )->explain_config;
  $e = entry( $report, 'prompt_cache' );
  is [ @$e{qw( value source )} ], [ 'off', '.raider.yml' ], 'the config file';
  is entry( $report, 'prompt_cache_ttl' )->{value}, '1h', 'the ttl is listed';
  $e = entry( app( root => $root, engine_options => { prompt_cache => 'on' } )->explain_config, 'prompt_cache' );
  is [ $e->{value}, $e->{shadowed} ], [ 'on', ['.raider.yml'] ], '-o over it';
};

done_testing;
