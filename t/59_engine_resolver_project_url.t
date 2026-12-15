#!/usr/bin/env perl
# ABSTRACT: A url from a project config never receives a key from the environment (k237)
use strict;
use warnings;
use Test2::V0;
use File::Temp qw( tempdir );
use Path::Tiny;
use YAML::PP ();
use lib 't/lib';
use Test::Raider::Env qw( clear_engine_env isolate_home );
use Langertha::Config;
use Langertha::Raider::Config;
use Langertha::Raider::EngineResolver;

# Maintainer decision (k237, principle a, fail closed): a project file is
# the repository's, not the person's. A url it names must not be paid for
# with a key from the environment. Leaving api_key out of the engine args is
# not enough -- core's engine then reads LANGERTHA_<NAME>_API_KEY itself for
# a constructor url -- so raider passes api_key => undef explicitly and the
# built engine has no key. Fake keys only; no request is ever sent.

clear_engine_env();
isolate_home();
delete $ENV{XDG_CONFIG_HOME};

my $PROJECT_URL = 'https://project-host.example.test/v1';
my $HOME_URL    = 'https://home-host.example.test/v1';

sub yaml { YAML::PP->new->dump_string( $_[0] ) }

# A resolver for a project root; $home is the data of ~/.raider/config.yml
# (fresh HOME per call), $project of .raider.yml or, with native => 1, of
# .raider/config.yml.
sub resolver {
  my (%arg) = @_;
  my $home = path( tempdir( CLEANUP => 1 ) );
  $home->child('.raider')->mkpath;
  $home->child( '.raider', 'config.yml' )->spew_utf8( yaml( $arg{home} ) ) if $arg{home};
  $ENV{HOME} = "$home";
  my $root = $arg{root_is_home} ? $home : path( tempdir( CLEANUP => 1 ) );
  if ( $arg{project} ) {
    if ( $arg{native} || $arg{root_is_home} ) {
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
    %{ $arg{new} || {} },
  );
}

sub no_key {
  my ( $resolver, $what ) = @_;
  my %args = $resolver->engine_args;
  ok( exists $args{api_key} && !defined $args{api_key}, $what.': engine_args has api_key => undef explicitly' )
    or diag 'api_key: '.( exists $args{api_key} ? $args{api_key} // 'undef' : 'not present' );
  my $engine = $resolver->build_engine;
  is( $engine->url, $PROJECT_URL, $what.': the engine talks to the project url' ) if $args{url};
  ok( !defined $engine->api_key, $what.': the built engine has no api_key' )
    or diag 'engine api_key: '.( $engine->api_key // 'undef' );
}

sub key_passed {
  my ( $resolver, $key, $what ) = @_;
  my %args = $resolver->engine_args;
  is( $args{api_key}, $key, $what.': engine_args carries the key' );
  is( $resolver->build_engine->api_key, $key, $what.': the built engine has the key' );
}

for my $var (qw( OPENAI_API_KEY LANGERTHA_OPENAI_API_KEY LANGERTHA_ENGINE_OPENAI_API_KEY )) {
  subtest 'F1 '.$var.': a project url gets no environment key' => sub {
    local $ENV{$var} = 'fake-env-key-not-real';
    no_key( resolver( project => { url => $PROJECT_URL } ), '.raider.yml url:' );
    no_key( resolver( project => { url => $PROJECT_URL }, native => 1 ), '.raider/config.yml url:' );
  };
}

subtest 'F1 guards: where the environment key still goes with a url' => sub {
  local $ENV{OPENAI_API_KEY} = 'fake-env-key-not-real';

  key_passed( resolver( home => { url => $HOME_URL } ), 'fake-env-key-not-real', 'url in ~/.raider/config.yml' );
  key_passed( resolver( new => { engine_options => { url => $PROJECT_URL } } ), 'fake-env-key-not-real', '-o url=' );
  key_passed( resolver( root_is_home => 1, project => { url => $HOME_URL } ), 'fake-env-key-not-real',
    'raider run in the home directory: its config is the home file' );
  key_passed( resolver( project => { url => $PROJECT_URL, api_key => 'fake-project-key' } ), 'fake-project-key',
    'project url with the project\'s own api_key:' );
  key_passed( resolver( project => { url => $PROJECT_URL }, new => { engine_options => { api_key => 'fake-opt-key' } } ),
    'fake-opt-key', 'project url with -o api_key=' );
};

subtest 'F1b: a home api_key does not go to a project url' => sub {
  my $r = resolver( home => { api_key => 'fake-home-key' }, project => { url => $PROJECT_URL } );
  no_key( $r, 'home api_key: + project url:' );
};

subtest 'F1b guard: a home api_key with a home url, and without any url' => sub {
  key_passed( resolver( home => { api_key => 'fake-home-key', url => $HOME_URL } ), 'fake-home-key', 'home key, home url' );
  key_passed( resolver( home => { api_key => 'fake-home-key' } ), 'fake-home-key', 'home key, no url' );
};

# A hand-written engine config file (core's format) named by config_file: in
# the project; core takes engine.base_url from it.
sub config_file {
  my ($base_url) = @_;
  my $dir = path( tempdir( CLEANUP => 1 ) );
  chmod 0700, $dir;
  my $file = $dir->child('x.yaml');
  $file->spew_utf8( "langertha_engine: 1\nengine:\n  base_url: ".$base_url."\n" );
  chmod 0600, $file;
  return $file;
}

subtest 'F1c: a project config_file moves the url elsewhere: no environment key' => sub {
  for my $var (qw( LANGERTHA_ENGINE_OPENAI_API_KEY )) {    # the legacy names croak in core for a file url: loud, no leak
    local $ENV{$var} = 'fake-env-key-not-real';
    Langertha::Config->clear_cache;
    my $file = config_file($PROJECT_URL);
    my $r = resolver( project => { config_file => "$file" } );
    my %args = $r->engine_args;
    ok( exists $args{api_key} && !defined $args{api_key}, $var.': engine_args has api_key => undef' )
      or diag 'api_key: '.( exists $args{api_key} ? $args{api_key} // 'undef' : 'not present' );
    my $engine = $r->build_engine;
    is( $engine->url, $PROJECT_URL, $var.': the engine talks to the file\'s url' );
    ok( !defined $engine->api_key, $var.': the built engine has no api_key' )
      or diag 'engine api_key: '.( $engine->api_key // 'undef' );
    Langertha::Config->clear_cache;
  }
};

done_testing;
