#!/usr/bin/env perl
# ABSTRACT: A project config's plugins: never reach the engine (k239)
use strict;
use warnings;
use Test2::V0;
use File::Temp qw( tempdir );
use Path::Tiny;
use YAML::PP ();
use lib 't/lib';
use Test::Raider::Env qw( clear_engine_env isolate_home );
use Test::Raider::RecordingPlugin;
use Langertha::Raider::Config;
use Langertha::Raider::EngineResolver;

# Maintainer line (k237, ADR 0041), decision k239 option (a): what a project
# layer sets must never bring the person's keys or foreign code to a foreign
# host. plugins: in a project's .raider.yml or .raider/config.yml is not an
# app key, so it reaches the engine constructor, where core's PluginHost
# loads any '+Class' and calls ->new: foreign code chosen by a cloned
# repository. Until k213's approval exists, no plugins: of a project layer
# is passed or constructed, and `config explain` says it was ignored. The
# home file's plugins:, -o and the constructor stay as they are.
#
# The plugin is Test::Raider::RecordingPlugin: harmless, it notes each
# construction in @Test::Raider::RecordingPlugin::BUILT. No request is sent.

clear_engine_env();
isolate_home();
delete $ENV{XDG_CONFIG_HOME};

my $PLUGIN = '+Test::Raider::RecordingPlugin';

sub yaml { YAML::PP->new->dump_string( $_[0] ) }

# Same shape as t/59_engine_resolver_project_url.t: $arg{home} is the data of
# ~/.raider/config.yml (fresh HOME per call), $arg{project} of .raider.yml or,
# with native => 1, of .raider/config.yml.
sub resolver {
  my (%arg) = @_;
  my $home = path( tempdir( CLEANUP => 1 ) );
  $home->child('.raider')->mkpath;
  $home->child( '.raider', 'config.yml' )->spew_utf8( yaml( $arg{home} ) ) if $arg{home};
  $ENV{HOME} = "$home";
  my $root = path( tempdir( CLEANUP => 1 ) );
  if ( $arg{project} ) {
    if ( $arg{native} ) {
      $root->child('.raider')->mkpath;
      $root->child( '.raider', 'config.yml' )->spew_utf8( yaml( $arg{project} ) );
    }
    else {
      $root->child('.raider.yml')->spew_utf8( yaml( $arg{project} ) );
    }
  }
  return Langertha::Raider::EngineResolver->new(
    config => Langertha::Raider::Config->new( root => "$root" ),
    engine => 'openai',
    api_key => 'fake-key-not-real',
    %{ $arg{new} || {} },
  );
}

# The plugin classes the built engine constructs (plugin_instances is lazy).
sub constructed {
  my ($resolver) = @_;
  @Test::Raider::RecordingPlugin::BUILT = ();
  my $engine = $resolver->build_engine;
  $engine->plugin_instances;
  return [ @Test::Raider::RecordingPlugin::BUILT ];
}

sub project_plugins_ignored {
  my ( $resolver, $what ) = @_;
  my %args = $resolver->engine_args;
  ok( !exists $args{plugins}, $what.': engine_args has no plugins' )
    or diag 'plugins: '.join( ', ', map { ref $_ ? 'ref' : $_ } @{ $args{plugins} || [] } );
  is( constructed($resolver), [], $what.': no plugin was constructed' );
}

sub plugin_passed {
  my ( $resolver, $what ) = @_;
  my %args = $resolver->engine_args;
  is( $args{plugins}, [$PLUGIN], $what.': engine_args carries the plugins' );
  is( constructed($resolver), ['Test::Raider::RecordingPlugin'], $what.': the plugin was constructed' );
}

subtest 'k239: a project plugins: is not passed and not constructed' => sub {
  project_plugins_ignored( resolver( project => { plugins => [$PLUGIN] } ), '.raider.yml top level' );
  project_plugins_ignored( resolver( project => { plugins => [$PLUGIN] }, native => 1 ), '.raider/config.yml top level' );
  project_plugins_ignored( resolver( project => { default => { plugins => [$PLUGIN] } } ), '.raider.yml default:' );
  project_plugins_ignored( resolver( project => { openai => { plugins => [$PLUGIN] } }, native => 1 ),
    '.raider/config.yml openai: section' );
  project_plugins_ignored( resolver( project => { plugins => [ $PLUGIN => {} ] } ),
    '.raider.yml plugin with its own args' );
};

subtest 'k239 guards: where plugins: still pass' => sub {
  plugin_passed( resolver( home => { plugins => [$PLUGIN] } ), '~/.raider/config.yml plugins:' );
  plugin_passed( resolver( new => { engine_options => { plugins => [$PLUGIN] } } ), '-o plugins=' );
  # a project that sets no plugins does not disturb the home's
  plugin_passed( resolver( home => { plugins => [$PLUGIN] }, project => { max_agent_depth => 2 } ),
    'home plugins: next to a project file without plugins:' );
};

subtest 'k239: -o plugins= wins and the project plugins: still does not leak in' => sub {
  my $r = resolver(
    project => { plugins => ['+Test::Raider::NoSuchPlugin'] },
    new     => { engine_options => { plugins => [$PLUGIN] } },
  );
  plugin_passed( $r, '-o over a project plugins:' );
};

# ASSUMPTION: with plugins: in both files the project's is dropped and the
# home file's applies (not "none at all"): the person's own list stays theirs.
subtest 'k239: home and project both set plugins: the home list applies' => sub {
  plugin_passed(
    resolver( home => { plugins => [$PLUGIN] }, project => { plugins => ['+Test::Raider::NoSuchPlugin'] } ),
    'home plugins: shadowed by a project plugins:',
  );
};

subtest 'k239: config explain names the ignored project plugins:' => sub {
  for my $case (
    [ '.raider.yml',        { project => { plugins => [$PLUGIN] } } ],
    [ '.raider/config.yml', { project => { plugins => [$PLUGIN] }, native => 1 } ],
  ) {
    my ( $label, $arg ) = @$case;
    my $r       = resolver(%$arg);
    my $explain = $r->config->explain('openai');
    my @hit     = grep { $_->{key} =~ /plugins/ } @{ $explain->{ignored} };
    is( scalar @hit, 1, $label.': plugins is listed once in explain ignored' );
    like( $hit[0]{key}, qr/plugins/, $label.': the entry names the key' );
    like( $hit[0]{reason}, qr/ignored|not loaded/i, $label.': the reason says it is ignored / not loaded' );
    ok( !( grep { $_->{key} eq 'plugins' } @{ $explain->{values} } ), $label.': plugins is not an effective value' );
  }
  my $home_only = resolver( home => { plugins => [$PLUGIN] } )->config->explain('openai');
  is( [ grep { $_->{key} =~ /plugins/ } @{ $home_only->{ignored} } ], [], 'guard: the home file\'s plugins: is not reported as ignored' );
};

done_testing;
