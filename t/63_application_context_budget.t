#!/usr/bin/env perl
# ABSTRACT: The context budget of a run: explicit, else the model's window, else 48_000; an optional cap; the main raider and a subagent get the same
use strict;
use warnings;
use Test2::V0;
use lib 't/lib';
use Test::Raider::Env qw( clear_engine_env isolate_home );
isolate_home();
BEGIN {
  eval { require Langertha::Engine::Virtual; 1 }
    or plan skip_all => 'needs Langertha::Engine::Virtual (Langertha 0.504 or later)';
}
use Path::Tiny;
use YAML::PP ();
use Langertha::Engine::Ollama;
use Langertha::Raider::CLI;
use Langertha::Raider::CLI::Output;
use Langertha::Raider::Subagent;
use Test::Raider::MockAI qw( mock_app );

# karr k211, ADR 0037 sections 1 and 2. The application used to hand every
# raider a fixed 40_000, a guard against a per-minute input rate limit.

clear_engine_env();

my @keep;
sub root {
  my ( $yml ) = @_;
  my $root = Path::Tiny->tempdir;
  push @keep, $root;
  $root->child('.raider.yml')->spew_utf8(YAML::PP->new->dump_string($yml)) if $yml;
  return ''.$root->realpath;
}

sub entry {
  my ( $report, $key ) = @_;
  my ( $hit ) = grep { $_->{key} eq $key } @{ $report->{values} };
  return $hit;
}

sub cli { Langertha::Raider::CLI->new(engine => 'openai', api_key => 'mock', @_) }

sub report_text {
  my ( $report ) = @_;
  my $out = '';
  open my $fh, '>', \$out or die $!;
  Langertha::Raider::CLI::Output->new(out => $fh, color => 0)->config_report($report);
  return $out;
}

subtest 'a model whose window is unknown: 48_000' => sub {
  my $app = mock_app(root => root());
  is($app->context_budget($app->mock_engine),
    { tokens => 48_000, source => 'fallback', uncapped => 48_000, capped => 0 }, 'the fallback, no cap');
  is($app->max_context_tokens, 48_000, 'max_context_tokens is that budget');
  is($app->max_context_tokens_cap, undef, 'the cap is off by default');
  is($app->_raider->max_context_tokens, 48_000, 'the main raider gets it');
  is($app->_raider->context_compress_threshold, 0.7, 'at the threshold 0.7');
};

subtest 'an explicit value wins' => sub {
  my $app = mock_app(root => root(), max_context_tokens => 120_000);
  is($app->context_budget($app->mock_engine),
    { tokens => 120_000, source => 'explicit', uncapped => 120_000, capped => 0 }, 'from the constructor');
  is($app->_raider->max_context_tokens, 120_000, 'the main raider gets it');

  my $yml = mock_app(root => root({ max_context_tokens => 90_000 }));
  like($yml->context_budget($yml->mock_engine), { tokens => 90_000, source => 'explicit' }, 'from the config file');
  is($yml->_raider->max_context_tokens, 90_000, 'the main raider gets it');
  ok(!exists { $yml->_engine_args }->{max_context_tokens}, 'the key stays with raider: not an engine argument');

  my $opt = mock_app(root => root({ max_context_tokens => 90_000 }), engine_options => { max_context_tokens => 70_000 });
  like($opt->context_budget, { tokens => 70_000, source => 'explicit' }, '-o over the config file');
  my $arg = mock_app(root => root({ max_context_tokens => 90_000 }), max_context_tokens => 60_000);
  like($arg->context_budget, { tokens => 60_000, source => 'explicit' }, 'the constructor over the config file');

  my $ollama = Langertha::Engine::Ollama->new(url => 'http://127.0.0.1:9', context_size => 8192);
  like($app->context_budget($ollama), { tokens => 120_000, source => 'explicit' }, 'and over the window of the model');
};

subtest 'the window of the model, where an engine knows it' => sub {
  my $app = mock_app(root => root());
  my $ollama = Langertha::Engine::Ollama->new(url => 'http://127.0.0.1:9', context_size => 8192);
  is($app->context_budget($ollama),
    { tokens => 8192, source => 'model', uncapped => 8192, capped => 0, detail => 'engine context_size' },
    'an engine told its context_size: that is the window');
  like($app->context_budget(Langertha::Engine::Ollama->new(url => 'http://127.0.0.1:9')),
    { tokens => 48_000, source => 'fallback' }, 'the same engine without one: unknown');
  like($app->context_budget, { tokens => 48_000, source => 'fallback' }, 'no engine: unknown');
};

subtest 'the cap: off by default, bites only when smaller' => sub {
  my $capped = mock_app(root => root(), max_context_tokens_cap => 40_000);
  is($capped->context_budget($capped->mock_engine),
    { tokens => 40_000, source => 'fallback', uncapped => 48_000, capped => 1, cap => 40_000 },
    'under the fallback: the budget is the cap');
  is($capped->max_context_tokens_cap, 40_000, 'the cap');
  is($capped->_raider->max_context_tokens, 40_000, 'the main raider gets the capped budget');

  my $above = mock_app(root => root(), max_context_tokens_cap => 100_000);
  is($above->context_budget($above->mock_engine),
    { tokens => 48_000, source => 'fallback', uncapped => 48_000, capped => 0, cap => 100_000 },
    'above the budget: changes nothing');
  is($above->_raider->max_context_tokens, 48_000, 'the main raider gets the budget');

  my $explicit = mock_app(root => root({ max_context_tokens_cap => 30_000 }), max_context_tokens => 200_000);
  is($explicit->context_budget,
    { tokens => 30_000, source => 'explicit', uncapped => 200_000, capped => 1, cap => 30_000 },
    'from the config file, under an explicit budget');
};

subtest 'a value that does not fit is ignored and reported' => sub {
  my $app = cli(root => root({ max_context_tokens => 'lots', max_context_tokens_cap => 0 }));
  like($app->context_budget, { tokens => 48_000, source => 'fallback', capped => 0 }, 'the fallback, no cap');
  my $report = $app->explain_config;
  like([ grep { $_->{key} =~ /\Amax_context/ } @{ $report->{ignored} } ], [
    { key => 'max_context_tokens', reason => 'not a positive integer' },
    { key => 'max_context_tokens_cap', reason => 'not a positive integer' },
  ], 'both among ignored');
  like(entry($report, 'max_context_tokens'), { value => 48_000, source => 'default' }, 'the entry shows what is used');
  is(entry($report, 'max_context_tokens_cap'), undef, 'no entry for the cap');
};

subtest 'config explain: the effective budget and where it comes from' => sub {
  my $fallback = cli(root => root())->explain_config;
  is(entry($fallback, 'max_context_tokens'),
    { key => 'max_context_tokens', value => 48_000, source => 'default', shadowed => [], applies_to => 'raider' },
    'unknown model: 48000 from default');
  is(entry($fallback, 'max_context_tokens_cap'), undef, 'no cap listed when none is set');
  is($fallback->{context_budget}, { tokens => 48_000, source => 'fallback', uncapped => 48_000, capped => 0 },
    'context_budget: fallback');
  like(report_text($fallback),
    qr/^context budget: 48000 tokens  \(fallback: the context window of the model is not known\)$/m, 'printed');

  my $explicit = cli(root => root({ max_context_tokens => 90_000 }), max_context_tokens => 120_000)->explain_config;
  like(entry($explicit, 'max_context_tokens'),
    { value => 120_000, source => 'max_context_tokens', shadowed => ['.raider.yml'], applies_to => 'raider' },
    'the constructor argument over the config file');
  like($explicit->{context_budget}, { tokens => 120_000, source => 'explicit', capped => 0 }, 'context_budget: explicit');
  like(report_text($explicit), qr/^context budget: 120000 tokens  \(explicit\)$/m, 'printed');

  my $yml = cli(root => root({ max_context_tokens => 90_000 }))->explain_config;
  like(entry($yml, 'max_context_tokens'), { value => 90_000, source => '.raider.yml' }, 'the config file as the source');

  my $model = Langertha::Raider::CLI->new(root => root(), engine => 'ollama',
    engine_options => { url => 'http://127.0.0.1:9', context_size => 8192 })->explain_config;
  like(entry($model, 'max_context_tokens'), { value => 8192, source => 'model (engine context_size)' },
    'the window of the model');
  like($model->{context_budget}, { tokens => 8192, source => 'model' }, 'context_budget: model');
  like(report_text($model), qr/^context budget: 8192 tokens  \(model: engine context_size\)$/m, 'printed');

  my $capped = cli(root => root({ max_context_tokens_cap => 40_000 }))->explain_config;
  like(entry($capped, 'max_context_tokens'), { value => 48_000, source => 'default' }, 'the budget before the cap');
  like(entry($capped, 'max_context_tokens_cap'), { value => 40_000, source => '.raider.yml', applies_to => 'raider' },
    'the cap with its source');
  like($capped->{context_budget}, { tokens => 40_000, source => 'fallback', capped => 1, cap => 40_000 },
    'context_budget: the cap bites');
  like(report_text($capped), qr/^context budget: 40000 tokens  \(max_context_tokens_cap; without it 48000, fallback: /m,
    'printed with the cap and the budget without it');

  my $idle = cli(root => root({ max_context_tokens_cap => 100_000 }))->explain_config;
  like($idle->{context_budget}, { tokens => 48_000, capped => 0, cap => 100_000 }, 'a cap above the budget does not bite');
  like(report_text($idle), qr/^context budget: 48000 tokens  \(fallback: /m, 'and is not named as the reason');
};

subtest 'a subagent gets the same resolution, for its own engine' => sub {
  my $child = sub {
    my ( $app ) = @_;
    return Langertha::Raider::Subagent->new(
      app             => $app,
      agent           => { name => 'x', description => 'x', body => 'X-BODY', tools => undef, disallowed => [] },
      depth           => 1,
      prompt          => 'do it',
      caller_servers  => $app->_tool_servers,
      on_caller_event => sub { },
    );
  };
  # The subagent holds its application weakly: each stays in a variable.
  my $plain = mock_app(root => root());
  is($child->($plain)->raider->max_context_tokens, 48_000, 'unknown model: 48_000');
  my $explicit = mock_app(root => root(), max_context_tokens => 120_000);
  is($child->($explicit)->raider->max_context_tokens, 120_000, 'the explicit value');
  my $capped_app = mock_app(root => root(), max_context_tokens_cap => 40_000);
  my $capped = $child->($capped_app);
  is($capped->raider->max_context_tokens, 40_000, 'the cap');
  is($capped->raider->context_compress_threshold, 0.7, 'the threshold');

  # The budget follows the subagent's engine, not the main one.
  my $app = mock_app(root => root());
  my $sub = $child->($app);
  my $mock = Test2::Mock->new(class => ref $sub->engine,
    add => [ get_context_size => sub { 16_384 } ]);
  is($sub->raider->max_context_tokens, 16_384, 'the window of the subagent\'s own engine');
  is($app->context_budget($app->mock_engine)->{tokens}, 48_000, 'while the main engine has none');
};

done_testing;
