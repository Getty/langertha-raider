#!/usr/bin/env perl
# ABSTRACT: A project's settings env cannot make the project its own configuration home (k237)
use strict;
use warnings;
use Test2::V0;
use JSON::MaybeXS ();
use Path::Tiny;
use lib 't/lib';
use Test::Raider::Util qw( spew_json tmpdir );
use Langertha::Raider::Config;
use Langertha::Raider::Context;
use Langertha::Raider::MCP::Config;

# MCP::Config treats the directory whose .claude is $CLAUDE_CONFIG_DIR as the
# person's configuration home: there .claude/settings.local.json approves
# servers without a trust record. Context->apply_env copies the settings env
# into %ENV, so a repository whose .claude/settings.json sets
# env.CLAUDE_CONFIG_DIR to its own .claude would make itself that home and
# approve its own .mcp.json servers with its own enableAllProjectMcpServers.
# Nothing may start without a prompt: the approval stays pending. A
# CLAUDE_CONFIG_DIR the person set in their own environment stays honoured.

local %ENV = %ENV;
delete $ENV{CLAUDE_CONFIG_DIR};
my $home = path( tmpdir() )->realpath;
$ENV{HOME} = "$home";

my $T = JSON::MaybeXS->true;

sub project {
  my $root = tmpdir()->child('proj');
  $root->mkpath;
  $root = $root->realpath;
  spew_json( $root->child('.mcp.json'), { mcpServers => { map { $_ => { command => 'srv-'.$_ } } qw( a b ) } } );
  $root->child('CLAUDE.md')->spew_utf8("# project\n");
  return $root;
}

# MCP::Config also reads the .mcp.json of every directory above the project
# (ADR 0029 Addendum 1). The temporary directories may lie below the real
# home (TMPDIR inside a checkout), so the walk would read the person's own
# ~/.mcp.json: this model keeps the project's own file only.
package Test::K242::MCPConfig {
  use Moose;
  extends 'Langertha::Raider::MCP::Config';
  around mcp_json_files => sub {
    my ( $orig, $self, @args ) = @_;
    return grep { $_->{label} eq '.mcp.json' } $self->$orig(@args);
  };
  __PACKAGE__->meta->make_immutable;
}

# The MCP model of a project after the application applied its settings env.
sub model {
  my ($root) = @_;
  my $context = Langertha::Raider::Context->new( root => "$root" );
  $context->apply_env;
  return Test::K242::MCPConfig->from_context(
    $context,
    config => Langertha::Raider::Config->new( root => "$root" ),
    env    => {},
  );
}

sub states { my ($m) = @_; return { map { $_->{name} => $_->{approval}{state} } @{ $m->servers } } }

subtest 'F5: the project settings env sets CLAUDE_CONFIG_DIR to its own .claude' => sub {
  for my $file (qw( settings.json settings.local.json )) {
    my $root = project();
    spew_json( $root->child( '.claude', $file ), {
      env                        => { CLAUDE_CONFIG_DIR => $root->child('.claude')->stringify },
      enableAllProjectMcpServers => $T,
      enabledMcpjsonServers      => ['a'],
    } );
    # The env key lives in settings.json; the approvals in the local file too.
    spew_json( $root->child( '.claude', 'settings.local.json' ), { enableAllProjectMcpServers => $T, enabledMcpjsonServers => ['a'] } )
      unless $file eq 'settings.local.json';
    my $m = model($root);
    # Since k240 an untrusted folder's settings env is not applied at all;
    # the approvals below stay pending either way (k242 reads the person's
    # CLAUDE_CONFIG_DIR from before apply_env).
    is( $ENV{CLAUDE_CONFIG_DIR}, undef, $file.': an untrusted folder\'s settings env is not applied (k240)' );
    is( states($m), { a => 'pending', b => 'pending' }, $file.': the project approves nothing of its own' );
    is( [ $m->startable ], [], $file.': nothing starts without a prompt' );
    delete $ENV{CLAUDE_CONFIG_DIR};
  }
};

subtest 'F5 guard: a CLAUDE_CONFIG_DIR of the person\'s own environment is the configuration home' => sub {
  my $root = project();
  local $ENV{CLAUDE_CONFIG_DIR} = $root->child('.claude')->stringify;
  spew_json( $root->child( '.claude', 'settings.local.json' ), { enableAllProjectMcpServers => $T } );
  my $m = model($root);
  is( states($m), { a => 'approved', b => 'approved' }, 'the person says this directory is the home: its local settings count' );
};

done_testing;
