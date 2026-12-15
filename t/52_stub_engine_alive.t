#!/usr/bin/env perl
# ABSTRACT: StubEngine alive answers from kill 0 where /proc/PID/stat is unreadable (k195)

use strict;
use warnings;

use Test2::V0;
use Path::Tiny;
use POSIX ();

use lib 't/lib';
use Test::Raider::StubEngine qw( alive );

# A directory with no stat files stands in for a procfs without them.
my $no_stat = Path::Tiny->tempdir;

my $child = fork;
die 'fork: '.$! unless defined $child;
if ( !$child ) { sleep 30; POSIX::_exit(0) }

ok( alive($child), 'a live child is alive (readable /proc, or kill 0 without one)' );

{
  local $Test::Raider::StubEngine::PROC_DIR = $no_stat->stringify;
  ok( !-e $no_stat->child( $child, 'stat' ), 'the simulated procfs has no stat for the pid' );
  ok( alive($child), 'a live pid is alive although /proc/PID/stat is unreadable' );
  ok( alive($$),     'this process is alive without /proc/PID/stat' );
}

kill 'KILL', $child;
waitpid $child, 0;

{
  local $Test::Raider::StubEngine::PROC_DIR = $no_stat->stringify;
  ok( !alive($child), 'a reaped pid is gone without /proc/PID/stat' );
}
ok( !alive($child), 'a reaped pid is gone with /proc' );

# A zombie is gone where stat shows it; only a procfs with stat can tell.
SKIP: {
  skip 'no readable /proc/PID/stat here', 2 unless -r '/proc/'.$$.'/stat';
  my $z = fork;
  die 'fork: '.$! unless defined $z;
  POSIX::_exit(0) unless $z;
  my $zombie;
  for ( 1 .. 50 ) {
    my $stat = eval { path( '/proc', $z, 'stat' )->slurp } // last;
    $zombie = substr( $stat, rindex( $stat, ')' ) + 2, 1 ) eq 'Z' and last;
    select undef, undef, undef, 0.1;
  }
  ok( $zombie, 'the exited, unreaped child shows as a zombie' );
  ok( !alive($z), 'a zombie counts as gone' );
  waitpid $z, 0;
}

done_testing;
