#!/usr/bin/env perl
# ABSTRACT: The binary build names every XS syntax module the engines load
#
# pp follows `use` lines, not the by-name `require` an XS boot does
# (Syntax::Operator::Equ's boot requires XS::Parse::Infix). A module missing
# from scripts/build-binary.sh is missing from the packed archive, and the
# binary dies on the first engine class. So: load every engine class, take
# every XS::Parse::* / Syntax::* module that came in, and require the build
# script to name it.

use strict;
use warnings;
use Test2::V0;
use Path::Tiny qw( path );
use Module::Runtime qw( require_module );
use Module::Pluggable::Object;

my $script = path('scripts/build-binary.sh');
skip_all 'scripts/ is not part of the built dist' unless $script->is_file;
my $build = $script->slurp_utf8;

my @engines = Module::Pluggable::Object->new(
  search_path => ['Langertha::Engine'], require => 0,
)->plugins;
ok scalar @engines, 'found engine classes';
for my $e (sort @engines) {
  eval { require_module($e); 1 } or note "skipped $e: ".( split /\n/, $@ )[0];
}

my @xs = sort map { ( my $m = $_ ) =~ s{/}{::}g; $m =~ s{\.pm\z}{}; $m }
  grep { m{\A(?:XS/Parse|Syntax)/} } keys %INC;

for my $m (@xs) {
  like $build, qr/-M \Q$m\E(?:\s|\\|$)/, "build-binary.sh packs $m";
}

# Named in -M, so pp aborts the build when the module is not installed: each
# must be a declared prerequisite or a transitive one of Langertha.
unlike $build, qr/-M YAML::XS\b/, 'no -M of YAML::XS (nothing declares it)';

done_testing;
