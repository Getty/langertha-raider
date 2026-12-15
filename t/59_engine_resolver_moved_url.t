#!/usr/bin/env perl
# ABSTRACT: A moved engine url: raider passes no environment key of its own (k218)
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

# Core 0.600 lets LANGERTHA_ENGINE_<NAME>_URL or an engine config file
# (engine.base_url) move an engine to another host, and then refuses to send
# the legacy key there. A key raider read from OPENAI_API_KEY itself and put
# into the constructor would bypass that rule: a constructor key is the
# caller's choice. So with a moved url and no explicit key raider hands the
# key lookup to core: engine_args carries no api_key. An explicit key
# (-o api_key=, api_key: in .raider.yml) stays the caller's. Fake keys only.

clear_engine_env();
isolate_home();
delete $ENV{XDG_CONFIG_HOME};

sub resolver {
  my ( $yml, %args ) = @_;
  my $root = path( tempdir( CLEANUP => 1 ) );
  $root->child('.raider.yml')->spew_utf8( YAML::PP->new->dump_string($yml) ) if $yml;
  return Langertha::Raider::EngineResolver->new(
    config => Langertha::Raider::Config->new( root => "$root" ),
    engine => 'openai',
    %args,
  );
}

# A hand-written core engine config file below its own XDG_CONFIG_HOME, with
# the owner and modes core demands.
sub engine_file {
  my ($base_url) = @_;
  my $xdg = path( tempdir( CLEANUP => 1 ) );
  my $dir = $xdg->child( 'langertha', 'engines' );
  $dir->mkpath;
  chmod 0700, $_ for $xdg, $xdg->child('langertha'), $dir;
  $dir->child('openai.yaml')->spew_utf8(
    "langertha_engine: 1\nengine:\n  base_url: ".$base_url."\n" );
  chmod 0600, $dir->child('openai.yaml');
  return $xdg;
}

local $ENV{OPENAI_API_KEY} = 'fake-env-key-not-real';

subtest 'the url is not moved: the environment key goes to the engine as before' => sub {
  my %args = resolver()->engine_args;
  is( $args{api_key}, 'fake-env-key-not-real', 'engine_args carries the environment key' );
};

subtest 'LANGERTHA_ENGINE_OPENAI_URL moves the url: no key of raider\'s own' => sub {
  local $ENV{LANGERTHA_ENGINE_OPENAI_URL} = 'https://gateway.example.test/v1';
  my %args = resolver()->engine_args;
  ok( !exists $args{api_key}, 'engine_args carries no api_key, core decides' )
    or diag 'api_key was: '.( $args{api_key} // 'undef' );
};

subtest 'a core engine config file moves the url: no key of raider\'s own' => sub {
  local $ENV{XDG_CONFIG_HOME} = engine_file('https://gateway.example.test/v1')->stringify;
  Langertha::Config->clear_cache;
  my %args = resolver()->engine_args;
  Langertha::Config->clear_cache;
  ok( !exists $args{api_key}, 'engine_args carries no api_key, core decides' )
    or diag 'api_key was: '.( $args{api_key} // 'undef' );
};

subtest 'an explicit key stays the caller\'s choice with a moved url' => sub {
  local $ENV{LANGERTHA_ENGINE_OPENAI_URL} = 'https://gateway.example.test/v1';
  my %opt = resolver( undef, engine_options => { api_key => 'fake-opt-key' } )->engine_args;
  is( $opt{api_key}, 'fake-opt-key', '-o api_key= still passes' );
  my %yml = resolver( { api_key => 'fake-yml-key' } )->engine_args;
  is( $yml{api_key}, 'fake-yml-key', 'api_key: in .raider.yml still passes' );
};

# k246: raider asks core (Langertha::Engine::X->url_is_moved) instead of
# deciding itself.

# A config_file core refuses (world-writable): url_is_moved croaks, which
# raider counts as moved, so no key of its own goes out before new croaks.
subtest 'a config_file core refuses counts as moved: no environment key (k246)' => sub {
  my $dir = path( tempdir( CLEANUP => 1 ) );
  chmod 0700, $dir;
  my $file = $dir->child('refused.yaml');
  $file->spew_utf8("langertha_engine: 1\nengine:\n  base_url: https://gateway.example.test/v1\n");
  chmod 0666, $file;
  Langertha::Config->clear_cache;
  my %args = resolver( undef, engine_options => { config_file => "$file" } )->engine_args;
  Langertha::Config->clear_cache;
  ok( !exists $args{api_key}, 'engine_args carries no api_key' )
    or diag 'api_key was: '.( $args{api_key} // 'undef' );
};

# Core does not move a url that is the engine's built-in one (after
# canonicalization) and then reads the engine's own key itself: raider
# passing that key is the same answer. Until k246 raider counted any url
# from the environment or a file as moved.
subtest 'LANGERTHA_ENGINE_OPENAI_URL equal to the built-in url is not moved: the environment key passes (k246)' => sub {
  for my $url ( 'https://api.openai.com/v1', 'HTTPS://API.OpenAI.com:443/v1/' ) {
    local $ENV{LANGERTHA_ENGINE_OPENAI_URL} = $url;
    my %args = resolver()->engine_args;
    is( $args{api_key}, 'fake-env-key-not-real', $url.': engine_args carries the environment key' );
  }
};

subtest 'an engine file whose base_url is the built-in url is not moved: the environment key passes (k246)' => sub {
  local $ENV{XDG_CONFIG_HOME} = engine_file('https://api.openai.com/v1')->stringify;
  Langertha::Config->clear_cache;
  my %args = resolver()->engine_args;
  Langertha::Config->clear_cache;
  is( $args{api_key}, 'fake-env-key-not-real', 'engine_args carries the environment key' );
};

done_testing;
