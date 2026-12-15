#!/usr/bin/env perl
# ABSTRACT: The claude_home default of Role::HomeDir: the home => undef guard, per consumer

use strict;
use warnings;
use Test2::V0;
use Path::Tiny;
use lib 't/lib';
use Test::Raider::Env qw( isolate_home );
use Langertha::Raider::Context;
use Langertha::Raider::Context::Layout;
use Langertha::Raider::Context::Memory;

# $ENV{HOME} is a throwaway directory: a consumer that fell back to it would
# answer with a path below it instead of undef.
my $real = isolate_home();
my $root = Path::Tiny->tempdir;

my %consumer = (
  'Context'         => 'Langertha::Raider::Context',
  'Context::Layout' => 'Langertha::Raider::Context::Layout',
  'Context::Memory' => 'Langertha::Raider::Context::Memory',
);

for my $name ( sort keys %consumer ) {
  my $class = $consumer{$name};
  my $new = sub { $class->new( root => "$root", $name eq q{Context::Memory} ? ( walk_dirs => ["$root"] ) : (), @_ ) };

  subtest $name => sub {
    local $ENV{CLAUDE_CONFIG_DIR};
    delete $ENV{CLAUDE_CONFIG_DIR};

    is( $new->( home => undef )->claude_home, undef,
      'home => undef without CLAUDE_CONFIG_DIR: undef, never the real home' );

    is( $new->( home => '/h' )->claude_home, '/h/.claude', 'home => /h: /h/.claude' );

    {
      local $ENV{CLAUDE_CONFIG_DIR} = '';
      is( $new->( home => undef )->claude_home, undef, 'an empty CLAUDE_CONFIG_DIR does not count' );
    }

    {
      local $ENV{CLAUDE_CONFIG_DIR} = '/cfg';
      is( $new->( home => '/h' )->claude_home, '/cfg', 'CLAUDE_CONFIG_DIR wins over home' );
      is( $new->( home => undef )->claude_home, '/cfg', 'CLAUDE_CONFIG_DIR is used even with home => undef' );
    }
  };
}

done_testing;
