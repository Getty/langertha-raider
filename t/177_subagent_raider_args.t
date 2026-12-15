#!/usr/bin/env perl
# ABSTRACT: a subagent's raider is built with every argument the main raider gets, except a named list (k205)
use strict;
use warnings;
use Test2::V0;
use lib 't/lib';
use Test::Raider::Env qw( isolate_home clear_engine_env );
isolate_home();
clear_engine_env();
BEGIN {
  eval { require Langertha::Engine::Virtual; 1 }
    or plan skip_all => 'needs Langertha::Engine::Virtual (Langertha 0.504 or later)';
}
use Path::Tiny;
use Langertha::Raider;
use Test::Raider::MockAI qw( mock_app );

delete @ENV{qw( RAIDER_HALL_SOCKET RAIDER_PACK_DIRS )};

# The main raider and a subagent's are built from one argument list
# (Langertha::Raider::Application's _raider_args). An argument that one of
# the two builders adds on its own is drift, unless it is named here with
# its reason.
# ADR 0028 decides session embeddings for the application's raider, and a
# subagent's raider is built by the same application: it follows the
# application's session_embeddings setting, so nothing is main-only (k229).
my %MAIN_ONLY = ();
my %SUBAGENT_ONLY = ();

# Every Langertha::Raider built, by its constructor arguments.
my @built;
my $new = Langertha::Raider->can('new');
{
  no warnings 'redefine';
  *Langertha::Raider::new = sub {
    my ( $class, @args ) = @_;
    push @built, {@args};
    return $class->$new(@args);
  };
}

my @keep;

sub arguments_of_a_run {
  my ( %a ) = @_;
  my $home = Path::Tiny->tempdir;
  my $root = Path::Tiny->tempdir;
  push @keep, $home, $root;
  $ENV{HOME} = $home->realpath->stringify;
  $root = $root->realpath;
  $root->child('CLAUDE.md')->spew_utf8("Project.\n") if $a{claude};
  @built = ();
  my $app = mock_app(
    root            => "$root",
    permission_mode => 'bypassPermissions',
    script          => [
      { tool_calls => [ [ agent => { description => 'd', prompt => 'THE-TASK', subagent_type => 'general-purpose' } ] ] },
      { text => 'child done' }, { text => 'parent done' },
    ],
  );
  is( $app->run_prompt('go')->{response}, 'parent done', 'the run with a subagent completes' );
  # Other raiders (a tool's own) are not this test's: the main one has the
  # application's engine, the subagent's is the one built during the run.
  my ($main)  = grep { $_->{engine} == $app->raider->engine } @built;
  my ($child) = grep { $_->{engine} != $app->raider->engine && exists $_->{_tool_gate} } @built;
  return ( $main, $child );
}

for my $layout ( [ 'Claude layout', claude => 1 ], [ 'native layout', claude => 0 ] ) {
  my ( $name, %a ) = @$layout;
  subtest $name => sub {
    my ( $main, $child ) = arguments_of_a_run(%a);
    ok( $main,  'the main raider was built' )      or return;
    ok( $child, 'the subagent\'s raider was built' ) or return;
    is( [ sort grep { !exists $child->{$_} } keys %$main ], [ sort keys %MAIN_ONLY ],
      'the subagent gets every argument of the main raider but the named ones' );
    is( [ sort grep { !exists $main->{$_} } keys %$child ], [ sort keys %SUBAGENT_ONLY ],
      'the subagent gets no argument the main raider lacks but the named ones' );
    is( $child->{no_session_embeddings}, $main->{no_session_embeddings}, 'and the same session embeddings setting' );
    ok( $child->{no_session_embeddings}, 'off: no history tool is mounted (ADR 0028)' );
    ok( exists $main->{_tool_hook}, 'the tool hook is one of them' ) if $a{claude};
  };
}

done_testing;
