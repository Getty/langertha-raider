#!/usr/bin/env perl
# ABSTRACT: Every key raider itself reads is a credential: never expanded into a remote MCP server (k237)
use strict;
use warnings;
use Test2::V0;
use JSON::MaybeXS ();
use Path::Tiny;
use lib 't/lib';
use Test::Raider::Env qw( isolate_home );
use Test::Raider::Util qw( tmpdir );
use Langertha::Raider::EngineResolver;
use Langertha::Raider::MCP::Config;

# ${VAR} in the url or headers of a remote server would send the variable's
# value to that server's host. Claude Code's own keys and LANGERTHA_*_API_KEY
# were already blanked; the keys raider reads itself were not: the engines'
# own variables (EngineResolver->api_key_env_vars), the search keys
# (BRAVE_API_KEY, SERPER_API_KEY, GOOGLE_API_KEY) and the Langfuse keys.
# A stdio server still gets them (the person's own process). Fake values only.

my $home = path(isolate_home())->realpath;
$ENV{HOME} = "$home";
my $json = JSON::MaybeXS->new( canonical => 1, utf8 => 1 );
my $root = tmpdir();

my @engine_keys = Langertha::Raider::EngineResolver->api_key_env_vars;
my @other_keys  = qw( BRAVE_API_KEY SERPER_API_KEY GOOGLE_API_KEY LANGFUSE_SECRET_KEY LANGFUSE_PUBLIC_KEY );

sub model {
  my ( $servers, $env ) = @_;
  $home->child('.claude.json')->spew_raw($json->encode({ mcpServers => $servers }));
  return Langertha::Raider::MCP::Config->new(
    root => "$root", claude_layout => 1, env => $env,
  );
}

ok( scalar @engine_keys, 'the resolver names engine key variables' );

for my $var ( @engine_keys, @other_keys ) {
  subtest $var => sub {
    my $m = model({
      r => {
        type    => 'http',
        url     => 'https://x.test/mcp?k=${'.$var.'}',
        headers => { Authorization => 'Bearer ${'.$var.'}' },
      },
      s => { command => 'srv', env => { K => '${'.$var.'}' } },
    }, { $var => 'fake-secret-not-real' } );

    ok( $m->is_credential_variable($var), 'is_credential_variable' );
    my $r = $m->server('r');
    is( $r->{url}, 'https://x.test/mcp?k=', 'url: expands to empty' );
    is( $r->{headers}, { Authorization => 'Bearer ' }, 'headers: expand to empty' );
    is( $r->{warnings}, [ '${'.$var.'} is a credential and is not passed to a remote server' ], 'warned' );
    is( $m->server('s')->{env}, { K => 'fake-secret-not-real' }, 'a stdio server still gets it' );
  };
}

done_testing;
