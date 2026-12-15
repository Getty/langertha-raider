package Test::Raider::Env;
# ABSTRACT: Keep tests off real engines and the real home directory

use strict;
use warnings;
use Exporter 'import';
use File::Temp qw( tempdir );
use Test2::API qw( context );
use Test::Raider::Util ();
use Time::HiRes ();

our @EXPORT_OK = qw( clear_engine_env isolate_home dev_raider startup_window wait_startup );

# Envs the installed Langertha engines read for a base URL or token but
# that don't end in _API_KEY, so the regex below doesn't catch them
# (checked against Langertha::Engine::* in the installed Langertha; see
# karr #52).
my @EXTRA_ENGINE_ENV = qw( HF_TOKEN REPLICATE_API_TOKEN OLLAMA_URL WHISPER_URL );

=func clear_engine_env

    use Test::Raider::Env qw( clear_engine_env );
    clear_engine_env();

Deletes every C<%ENV> entry that could let a raider subprocess reach a
real, paid engine: every variable whose name ends in C<_API_KEY>
(C<ANTHROPIC_API_KEY>, C<OPENAI_API_KEY>, C<MINIMAX_API_KEY>, the
C<LANGERTHA_*_API_KEY> alternates, and any engine added to
L<Langertha::Raider::CLI/env_var_for_engine> or autodetection later, since
the whole family follows that naming convention) plus the token/base-URL
envs that don't fit that pattern (C<HF_TOKEN>, C<REPLICATE_API_TOKEN>,
C<OLLAMA_URL>, C<WHISPER_URL>), and every C<LANGERTHA_ENGINE_*> variable
(core's moved url, key and the like for an engine), so a developer's own
gateway setup cannot leak into a test.

Call this once, before a test spawns C<bin/raider> or drives
L<Langertha::Raider::Hall>'s C<spawn> against the real binary, so a key
that merely happens to be set in the test runner's own environment (a
developer's shell, a CI secret meant for a different job) can never reach
the child process. Live tests opt in to real engines explicitly instead
(C<TEST_LANGERTHA_LIVE=1> plus a C<TEST_LANGERTHA_*_API_KEY>) and must not call this.

=cut

sub clear_engine_env {
  delete @ENV{ grep { /_API_KEY$/ || /\ALANGERTHA_ENGINE_/ } keys %ENV };
  delete @ENV{ @EXTRA_ENGINE_ENV };
  return;
}

=func isolate_home

    use Test::Raider::Env qw( isolate_home );
    my $home = isolate_home();

Points C<$ENV{HOME}> at a fresh temporary directory (removed at exit) and
returns it, so nothing the test builds reads the developer's real
F<~/.raider/> (packs in F<~/.raider/packs/>, see
L<Langertha::Raider::Packs/build_packs>) or real F<~/.claude/> (the Claude
Code layout of ADR 0019): C<$ENV{CLAUDE_CONFIG_DIR}> is deleted, so the
Claude directory is the one of the temporary home. Call it once at the top
of any test that loads packs or builds an application.

=cut

sub isolate_home {
  delete $ENV{CLAUDE_CONFIG_DIR};
  $ENV{HOME} = tempdir( CLEANUP => 1, DIR => Test::Raider::Util::tmp_root() );
  return $ENV{HOME};
}

=func dev_raider

    use Test::Raider::Env qw( dev_raider );
    my $raider = dev_raider();

Points C<RAIDER_HALL_RAIDER_BIN> at the F<raider> of the distribution under
test and returns its path: F<bin/raider> beside the F<lib> that
L<Langertha::Raider::Hall> was loaded from (C<prove -l>), F<script/raider>
beside F<blib/lib> (C<make test> in the C<dzil> build). A hall started by the
test runs that raider whatever F<raider> a C<$PATH> or an installed older
release offers, and the raider loads the modules of that same F<lib>
(first in C<PERL5LIB>). Dies when the distribution carries no executable
F<raider>.
The tests that start a hall call it; none sets the variable on its own.

=cut

sub dev_raider {
  require Langertha::Raider::Hall;
  require Path::Tiny;
  my $lib  = Path::Tiny::path( $INC{'Langertha/Raider/Hall.pm'} )->absolute->parent(3);
  my $root = $lib->parent;
  my ($bin) = grep { -x } map { $root->child( @$_ ) } [ 'bin', 'raider' ], [ 'script', 'raider' ];
  die "no executable raider in $root (bin/raider, script/raider)\n" unless $bin;
  $ENV{PERL5LIB} = join ':', grep { defined && length } "$lib", grep { $_ ne "$lib" } split /:/, $ENV{PERL5LIB} // '';
  return $ENV{RAIDER_HALL_RAIDER_BIN} = $bin->stringify;
}

=func startup_window

    use Test::Raider::Env qw( startup_window );
    alarm startup_window();

Seconds a test gives a spawned C<bin/raider> to start and reach what the test
waits for (a stub engine, a pid file): 180, or C<RAIDER_TEST_STARTUP_WINDOW>.
It is a guard against a hang, not a wait: a raider that is there earlier is
never waited for longer. A raider compiling Langertha and itself on a loaded
smoker needs far more than the seconds it takes on an idle machine.

=func wait_startup

    my $up = wait_startup( 'the stub engine', sub { -e $seen } );

Polls C<$cond> every 0.1 s until it holds or L</startup_window> is over and
returns whether it held. When the window ends first it says so with a
C<diag> ("startup timeout after N s: raider never reached ..."), so a report
can tell a raider that never started from one that would not die.

=cut

sub startup_window { $ENV{RAIDER_TEST_STARTUP_WINDOW} || 180 }

sub wait_startup {
  my ( $what, $cond ) = @_;
  my $deadline = Time::HiRes::time() + startup_window();
  until ( $cond->() ) {
    if ( Time::HiRes::time() > $deadline ) {
      my $ctx = context();
      $ctx->diag( 'startup timeout after '.startup_window().' s: raider never reached '.$what );
      $ctx->release;
      return 0;
    }
    select undef, undef, undef, 0.1;
  }
  return 1;
}

1;
