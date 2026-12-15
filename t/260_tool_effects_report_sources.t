#!/usr/bin/env perl
# ABSTRACT: explain_config's tool effects report names the source the permission gate sees, with configured MCP servers in front (k222)
use strict;
use warnings;
use Test2::V0;
use File::Temp qw( tempdir );
use FindBin;
use Path::Tiny;
use lib "$FindBin::Bin/lib";
BEGIN {
  eval { require Langertha::Engine::Virtual; 1 }
    or plan skip_all => 'needs Langertha::Engine::Virtual (Langertha 0.504 or later)';
}
use Test::Raider::Env qw( clear_engine_env isolate_home );
use Test::Raider::MockAI qw( mock_app );

clear_engine_env();
my $home = path(isolate_home())->realpath;
$ENV{HOME} = "$home";
my $script = path($FindBin::Bin)->child('lib', 'mcp-test-server.pl')->realpath->stringify;

$home->child('.raider')->mkpath;
$home->child('.raider', 'config.yml')->spew_utf8(
  "mcp:\n  alpha:\n    command: \"$^X\"\n    args: [ \"$script\", \"normal\" ]\n"
 ."  beta:\n    command: \"$^X\"\n    args: [ \"$script\", \"normal\" ]\n");

my $root = path(tempdir(CLEANUP => 1))->realpath;
my $app  = mock_app( root => "$root", script => [ { text => 'done' } ] );

is([ map { $_->name } @{ $app->configured_mcp->clients } ], [qw( alpha beta )], 'two configured MCP servers lead');

# What the gate sees: the source a run records per tool in _gather_tools_f.
my ( undef, undef, $gate ) = $app->_raider->_gather_tools_f->get;
my %report = map { $_->{name} => $_->{source} } @{ $app->explain_config->{tools} };

ok(defined $gate->{read_file}, 'the gate knows read_file');
is($gate->{read_file}, 'engine:3', 'the gate numbers raider\'s own servers after the two configured ones');
is($report{read_file}, $gate->{read_file}, 'the report names the same source for read_file as the gate');
for my $tool (sort grep { defined $report{$_} && defined $gate->{$_} } keys %report) {
  is($report{$tool}, $gate->{$tool}, 'same source for '.$tool);
}

done_testing;
