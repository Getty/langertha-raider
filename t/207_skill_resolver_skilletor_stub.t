#!/usr/bin/env perl
# ABSTRACT: The Skilletor skill resolver without a working Skilletor library (the retired 0.009000 stubs): one clear reason, never an exception
use strict;
use warnings;
use utf8;
use Test2::V0;
# The fake Skilletor of t/lib/skilletor-stub (package Skilletor without new) wins over any installed one.
use lib 't/lib/skilletor-stub';
use lib 't/lib';
use Test::Raider::Env qw( isolate_home clear_engine_env );
isolate_home();
clear_engine_env();
use Path::Tiny;
use JSON::MaybeXS ();
use Langertha::Raider::SkillResolver::Skilletor;
require Skilletor;

my $json = JSON::MaybeXS->new( canonical => 1, utf8 => 1 );
my $home = Path::Tiny->tempdir->realpath;
my $root = Path::Tiny->tempdir->realpath;
my $src  = Path::Tiny->tempdir->realpath;
$src->child('skills/foo/SKILL.md')->touchpath->spew_utf8("---\nname: foo\ndescription: Foo.\n---\nFOO\n");
$root->child('.claude/skilletor.json')->touchpath->spew_utf8( $json->encode( {
  sources => { mine => { local => "$src" } },
  install => { skills => [qw( foo@mine nope@mine )] },
} ) );

ok( !Skilletor->can('new'), 'the fake Skilletor has no new' );

my $r = Langertha::Raider::SkillResolver::Skilletor->new( home => "$home", project_dir => "$root" );
ok( $r->has_config, 'a skilletor.json exists' );

my @out;
ok( lives { @out = map { scalar $r->resolve($_) } qw( foo nope ) }, 'no exception' );
is( \@out, [ undef, undef ], 'nothing resolves' );

my $why = $r->why_unresolved('foo');
like( $why, qr/\Askilletor: .*Perl port.*retired/i, 'the reason says the Perl port is retired' );
like( $why, qr/install/i, 'and names what to install' );
unlike( $why, qr{\Q$home\E|/home/}, 'without home paths' );
is( $r->why_unresolved('nope'), $why, 'every name gets the same reason' );
ok( !$r->has_skilletor, 'no Skilletor object was built' );

my $r2 = Langertha::Raider::SkillResolver::Skilletor->new( home => "$home", project_dir => undef );
is( $r2->why_unresolved('foo'), undef, 'without a skilletor.json there is nothing to say' );

done_testing;
