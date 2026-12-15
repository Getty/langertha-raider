#!/usr/bin/env perl
# ABSTRACT: model.usage carries input_includes_cache; subagent_tokens and token_stats count the whole prompt (k224, ADR 0013/0034)
use strict;
use warnings;
use Test2::V0;
use FindBin;
use Path::Tiny;
use lib "$FindBin::Bin/lib";
use Test::Raider::Env qw( clear_engine_env isolate_home );
use Test::Raider::MockAI qw( mock_app );
use Langertha::Raider::Plugin::Events;
use Langertha::Raider::Plugin::Trace;
use Langertha::Raider::Subagent;

clear_engine_env();
isolate_home();
my $host = bless {}, q(Fake::Host);

# On the Anthropic wire the cache counts are counted beside input_tokens
# (Langertha::Usage input_includes_cache 0), on the OpenAI wire they are a
# breakdown of it (1). Same rule as Langertha::Raider->_usage_prompt_tokens (k219).
my %anthropic = ( model => 'claude-haiku-4-5', usage => { input_tokens => 5, output_tokens => 2,
  cache_read_input_tokens => 900, cache_creation_input_tokens => 40 } );
my %openai = ( model => 'gpt-4o', usage => { prompt_tokens => 1000, completion_tokens => 3,
  prompt_tokens_details => { cached_tokens => 900 } } );

subtest 'the model.usage event carries input_includes_cache when the usage has it' => sub {
  my @events;
  my $plugin = Langertha::Raider::Plugin::Events->new( host => $host,
    on_event => sub { my ( $type, %p ) = @_; push @events, { type => $type, %p } } );
  $plugin->plugin_after_llm_response( { %anthropic }, 1 )->get;
  is $events[-1]{input_includes_cache}, 0, 'anthropic: false, and present (defined)';
  $plugin->plugin_after_llm_response( { %openai }, 1 )->get;
  is $events[-1]{input_includes_cache}, 1, 'openai: true';
};

subtest 'subagent_tokens: the whole prompt plus output' => sub {
  my $app = mock_app( root => '' . Path::Tiny->tempdir->realpath );
  my $sub = Langertha::Raider::Subagent->new( app => $app, agent => $app->context->agent_catalog->find('general-purpose'),
    depth => 1, prompt => 'x', caller_servers => $app->_tool_servers, on_caller_event => sub { } );
  my %base = ( purpose => 'chat', input_tokens => 5, output_tokens => 2, cache_read_tokens => 900, cache_write_tokens => 40 );

  $sub->event('model.usage', %base, input_includes_cache => 0);
  is $sub->usage_pairs->[1], 5 + 900 + 40 + 2, 'anthropic shape: input + cache read + cache write + output';

  $sub->event('model.usage', purpose => 'chat', input_tokens => 1000, output_tokens => 3,
    cache_read_tokens => 900, input_includes_cache => 1);
  is $sub->usage_pairs->[1], 1000 + 3, 'openai shape: the cache count is not added again';

  $sub->event('model.usage', %base);
  is $sub->usage_pairs->[1], 5 + 2, 'flag unknown: input as reported';
};

subtest 'Trace token_stats: the whole prompt' => sub {
  my $trace = sub { Langertha::Raider::Plugin::Trace->new( host => $host, out => \*STDERR, color => 0 ) };
  my $t = $trace->();
  $t->plugin_after_llm_response( { %anthropic }, 1 )->get;
  is $t->token_stats->{prompt}, 5 + 900 + 40, 'anthropic shape: input + cache read + cache write';
  is $t->token_stats->{completion}, 2, 'completion unchanged';
  my $o = $trace->();
  $o->plugin_after_llm_response( { %openai }, 1 )->get;
  is $o->token_stats->{prompt}, 1000, 'openai shape: not double-counted';
};

done_testing;
