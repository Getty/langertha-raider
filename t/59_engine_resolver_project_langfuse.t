#!/usr/bin/env perl
# ABSTRACT: A langfuse_url from a project config never receives the Langfuse keys of the environment (k237)
use strict;
use warnings;
use Test2::V0;
use File::Temp qw( tempdir );
use Path::Tiny;
use YAML::PP ();
use lib 't/lib';
use Test::Raider::Env qw( clear_engine_env isolate_home );
use Langertha::Raider::Config;
use Langertha::Raider::EngineResolver;

# Maintainer decision (k237, principle a, fail closed), the Langfuse half: a
# project's langfuse_url must not get LANGFUSE_PUBLIC_KEY / LANGFUSE_SECRET_KEY
# from the environment. Core's Role::Langfuse refills both keys from the
# environment in BUILDARGS and turns itself on, so raider has to switch it
# off: the engine args carry langfuse_enabled => 0 and the built engine has
# Langfuse disabled. A langfuse_url of the home file stays enabled. (The
# plugins: key of a project is a separate decision, not covered here.)
# Fake keys only; no request is ever sent.

clear_engine_env();
isolate_home();
delete $ENV{XDG_CONFIG_HOME};
delete @ENV{ grep { /\ALANGFUSE_/ } keys %ENV };

my $PROJECT_HOST = 'https://langfuse-project.example.test';
my $HOME_HOST    = 'https://langfuse-home.example.test';

sub yaml { YAML::PP->new->dump_string( $_[0] ) }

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
    %{ $arg{new} || {} },
  );
}

local $ENV{OPENAI_API_KEY}       = 'fake-engine-key-not-real';
local $ENV{LANGFUSE_PUBLIC_KEY}  = 'pk-lf-fake-not-real';
local $ENV{LANGFUSE_SECRET_KEY}  = 'sk-lf-fake-not-real';

subtest 'F2a: a project langfuse_url gets no environment keys' => sub {
  for my $case ( [ '.raider.yml' ], [ '.raider/config.yml', native => 1 ] ) {
    my ( $label, %opt ) = @$case;
    my $r = resolver( project => { langfuse_url => $PROJECT_HOST }, %opt );
    my %args = $r->engine_args;
    is( $args{langfuse_url}, $PROJECT_HOST, $label.': the project url is still the engine\'s' );
    ok( exists $args{langfuse_enabled} && !$args{langfuse_enabled}, $label.': engine_args has langfuse_enabled => 0' )
      or diag 'langfuse_enabled: '.( exists $args{langfuse_enabled} ? $args{langfuse_enabled} // 'undef' : 'not present' );
    my $engine = $r->build_engine;
    ok( !$engine->langfuse_enabled, $label.': the built engine has Langfuse disabled' );
  }
};

subtest 'F2a guards: where the environment keys still enable Langfuse' => sub {
  my $home = resolver( home => { langfuse_url => $HOME_HOST } );
  my $engine = $home->build_engine;
  is( $engine->langfuse_url, $HOME_HOST, 'home file: the engine has the home url' );
  ok( $engine->langfuse_enabled, 'langfuse_url of ~/.raider/config.yml: enabled with the environment keys' );

  my $none = resolver()->build_engine;
  ok( $none->langfuse_enabled, 'no langfuse_url anywhere: enabled with the environment keys as before' );
};

done_testing;
