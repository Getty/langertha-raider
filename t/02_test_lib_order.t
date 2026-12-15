#!/usr/bin/env perl
# ABSTRACT: Every test that loads a t/lib module puts t/lib on @INC first (k247)

use strict;
use warnings;
use Test2::V0;
use Path::Tiny;

# A CPAN tester runs `make test`, which does not pass -It/lib. A test that
# loads Test::Raider::* before its own `use lib` then dies with "Can't locate".
# `use` statements run in source order, so the `use lib` has to come first.

my $lib   = path('t/lib');
my $tests = path('t');

plan skip_all => 'run from the dist root (no t/lib here)' unless $lib->is_dir;

my @modules;
$lib->visit(
  sub {
    my ( $file ) = @_;
    return unless $file->basename =~ /\.pm\z/;
    my $name = $file->relative($lib)->stringify;
    $name =~ s/\.pm\z//;
    $name =~ s{/}{::}g;
    push @modules, $name;
  },
  { recurse => 1 },
);
ok( scalar @modules, 'found modules in t/lib' );

my $module_re = join '|', map { quotemeta } @modules;

# The first line of $text that loads a t/lib module and the first line that
# puts t/lib on @INC; undef when there is none.
sub first_lines {
  my ( $text ) = @_;
  my ( $load, $inc );
  my $n = 0;
  for my $line ( split /\n/, $text ) {
    $n++;
    last if $line =~ /^__(?:END|DATA)__\b/;
    next if $line =~ /^\s*#/;
    $inc  //= $n if $line =~ /^\s*use\s+lib\b.*(?:t\/lib|FindBin)/;
    $load //= $n if $line =~ /^\s*(?:use|require)\s+(?:$module_re)\b/;
  }
  return ( $load, $inc );
}

# The guard has to see a bad file, or it proves nothing.
{
  my ( $load, $inc ) = first_lines(
    "use strict;\nuse Test::Raider::Util qw( tmpdir );\nuse lib 't/lib';\n" );
  is( [ $load, $inc ], [ 2, 3 ], 'guard sees a load before the use lib' );
  ( $load, $inc ) = first_lines(
    "use lib 't/lib';\nuse Test::Raider::Util qw( tmpdir );\n" );
  is( [ $load, $inc ], [ 2, 1 ], 'guard sees the use lib first' );
}

my @files;
$tests->visit(
  sub {
    my ( $file ) = @_;
    push @files, $file if $file->basename =~ /\.t\z/;
  },
  { recurse => 1 },
);
@files = sort { $a->stringify cmp $b->stringify } @files;
ok( scalar @files, 'found test files' );

for my $file (@files) {
  next if $file->stringify eq $0;
  my ( $load, $inc ) = first_lines( $file->slurp_utf8 );
  next unless defined $load;
  ok( defined $inc && $inc < $load,
    $file->stringify.' puts t/lib on @INC before its first t/lib module' )
    or diag 'first t/lib module loaded on line '.$load.', '
      .( defined $inc ? 'use lib on line '.$inc : 'no use lib for t/lib' );
}

done_testing;
