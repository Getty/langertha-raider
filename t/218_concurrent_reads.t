#!/usr/bin/env perl
# ABSTRACT: Consecutive calls of the read-only stock tools run as one group, each through the whole path of a call (k207)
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
use JSON::MaybeXS ();
use MCP::Server;
use Net::Async::MCP;
use Path::Tiny;
use Time::HiRes qw( time );
use Test::Raider::MockAI qw( mock_app );
use Test::Raider::Util qw( every_call_has_one_result );

delete @ENV{qw( RAIDER_HALL_SOCKET RAIDER_PACK_DIRS CLAUDE_CONFIG_DIR )};

# A Claude project whose PreToolUse hook writes the tool's Claude name to
# pre.log and then waits on the loop: 0.6 s for a call whose input says
# SLOW, else 0.2 s. A tool of the stock servers runs in one piece, so it is
# the hook's wait that shows whether two calls are under way at once.
my $json = JSON::MaybeXS->new( canonical => 1, utf8 => 1 );
my @keep;

sub project {
  my ( %a ) = @_;
  my $home = Path::Tiny->tempdir;
  my $root = Path::Tiny->tempdir;
  push @keep, $home, $root;
  $ENV{HOME} = $home->realpath->stringify;
  $root = $root->realpath;
  $root->child('CLAUDE.md')->spew_utf8("Project.\n");
  $root->child('a.txt')->spew_utf8("ALPHA\n");
  $root->child('b.txt')->spew_utf8("BETA\n");
  $root->child('SLOW.txt')->spew_utf8("SLOW ONE\n");
  $root->child('secret.txt')->spew_utf8("SECRET\n");
  $root->child('.claude/agents/scribe.md')->touchpath->spew_utf8("---\nname: scribe\ndescription: Reads notes.\n---\nSCRIBE-BODY\n");
  $root->child('.claude/settings.json')->spew_raw( $json->encode( {
    hooks => { PreToolUse => [ { hooks => [ { type => 'command', command => '${CLAUDE_PROJECT_DIR}/hooks/pre' } ] } ] },
    %{ $a{settings} // {} },
  } ) );
  my $f = $root->child('hooks/pre');
  $f->touchpath->spew_raw( join "\n", '#!/bin/sh', 'in=$(cat)',
    q{printf '%s\n' "$(printf '%s' "$in" | sed -e 's/.*"tool_name":"\([A-Za-z_]*\)".*/\1/')" >> "$CLAUDE_PROJECT_DIR/pre.log"},
    'case "$in" in *SLOW*) sleep 0.6 ;; *) sleep 0.2 ;; esac', '' );
  $f->chmod(0755);
  return $root;
}

sub app_for {
  my ( $root, %a ) = @_;
  my @events;
  my $app = mock_app(
    root            => "$root",
    claude          => 1,
    permission_mode => 'bypassPermissions',
    on_event        => sub { my ( $type, %p ) = @_; push @events, { type => $type, at => time, %p } },
    %a,
  );
  return ( $app, \@events );
}

# The tool.call and tool.result events as 'call c1', 'result c1', ...
sub flow { [ map { ( $_->{type} =~ s/\Atool\.//r ).' '.$_->{call} } grep { $_->{type} =~ /\Atool\.(?:call|result)\z/ } @{ $_[0] } ] }
sub tool_events { [ grep { $_->{type} =~ /\Atool\.(?:call|result)\z/ } @{ $_[0] } ] }
sub texts { [ map { join '', map { $_->{text} // '' } @{ $_->{result}{content} } } @{ $_[0]->mock_engine->results } ] }

local %ENV = %ENV;

subtest 'four read-only calls of one turn are under way at once; each takes the whole path' => sub {
  my $root = project();
  my ( $app, $events ) = app_for( $root, script => [
    { tool_calls => [ [ read_file => { path => 'a.txt' } ], [ grep => { pattern => 'BETA' } ],
      [ glob => { pattern => '*.txt' } ], [ list_files => { path => '.' } ] ] },
    { text => 'done' },
  ] );
  my $session = $app->create_session;
  is( $app->run_prompt( 'go', session => $session )->{response}, 'done', 'the run answers' );

  is( [ @{ flow($events) }[ 0 .. 3 ] ], [ 'call c1', 'call c2', 'call c3', 'call c4' ],
    'every call began before the first one had its result' );
  every_call_has_one_result( tool_events($events), 'events: one tool.call and one tool.result per call' );
  is( [ sort $root->child('pre.log')->lines( { chomp => 1 } ) ], [qw( Glob Grep LS Read )], 'PreToolUse ran once for every call' )
    or diag $root->child('pre.log')->slurp_utf8;
  is( scalar( grep { $_->{type} eq 'hook.ran' && $_->{hook_event} eq 'PreToolUse' } @$events ), 4, 'and reported each run' );

  my $texts = texts($app);
  is( [ map { $_->{tool_call}->name } @{ $app->mock_engine->results } ], [qw( read_file grep glob list_files )], 'results in call order' );
  like( $texts, [ qr/ALPHA/, qr/b\.txt/, qr/a\.txt/, qr/hooks\// ], 'each call its own result' );

  my $journal = $app->session_store->read( $session->id );
  is( $journal->unknown_calls, [], 'the journal pairs every tool.call with its tool.result' );
  every_call_has_one_result( tool_events( $journal->events ), 'journal: one tool.call and one tool.result per call' );
};

subtest 'results reach the model in call order, whichever call ends first' => sub {
  my $root = project();
  my ( $app, $events ) = app_for( $root, script => [
    { tool_calls => [ [ read_file => { path => 'SLOW.txt' } ], [ read_file => { path => 'a.txt' } ] ] },
    { text => 'done' },
  ] );
  is( '' . $app->run('go'), 'done', 'the run answers' );
  is( flow($events), [ 'call c1', 'call c2', 'result c2', 'result c1' ], 'the second call ended first' );
  like( texts($app), [ qr/SLOW ONE/, qr/ALPHA/ ], 'the results are in call order' );
  my @tool_msgs = grep { $_->{role} eq 'tool' } @{ $app->mock_engine->requests->[-1]{messages} };
  like( [ map { $_->{content} } @tool_msgs ], [ qr/SLOW ONE/, qr/ALPHA/ ], 'and so the model reads them' );
};

subtest 'the group\'s first call is the slow one: its result comes last, the model still reads call order' => sub {
  my $root = project();
  my ( $app, $events ) = app_for( $root, script => [
    { tool_calls => [ [ read_file => { path => 'SLOW.txt' } ], [ read_file => { path => 'a.txt' } ],
      [ write_file => { path => 'a.txt', content => "OMEGA\n" } ] ] },
    { text => 'done' },
  ] );
  is( '' . $app->run('go'), 'done', 'the run answers' );
  my $flow = flow($events);
  is( [ @$flow[ 0, 1 ] ], [ 'call c1', 'call c2' ], 'both reads began together' );
  is( [ @$flow[ 2, 3 ] ], [ 'result c2', 'result c1' ], 'c2 ended first, c1 is the slow read' );
  is( [ @$flow[ 4, 5 ] ], [ 'call c3', 'result c3' ], 'the write follows the whole group' );
  like( texts($app), [ qr/SLOW ONE/, qr/ALPHA/, qr/./ ], 'the results are in call order' );
};

subtest 'a call the rules deny and one with bad arguments get each their own result; the others run' => sub {
  my $root = project( settings => { permissions => { deny => ['Read(./secret.txt)'] } } );
  my ( $app, $events ) = app_for( $root, script => [
    { tool_calls => [ [ read_file => { path => 'a.txt' } ], [ read_file => { path => 'secret.txt' } ],
      [ read_file => {} ], [ read_file => { path => 'b.txt' } ] ] },
    { text => 'done' },
  ] );
  is( '' . $app->run('go'), 'done', 'the run answers' );
  is( [ @{ flow($events) }[ 0 .. 3 ] ], [ 'call c1', 'call c2', 'call c3', 'call c4' ], 'one group' );
  my $results = $app->mock_engine->results;
  my $texts   = texts($app);
  like( $texts->[0], qr/ALPHA/, 'the first read runs' );
  like( $texts->[1], qr/Permission to use read_file has been denied/, 'the denied call gets the refusal' );
  unlike( $texts->[1], qr/SECRET/, 'and did not run' );
  ok( $results->[2]{result}{isError}, 'the call without a path is an error' );
  unlike( $texts->[2], qr/denied|ALPHA|BETA/, 'of its own: the inputSchema check' );
  like( $texts->[3], qr/BETA/, 'the read after them runs' );
  is( [ map { $_->{call} } grep { $_->{type} eq 'permission.denied' } @$events ], ['c2'], 'the gate decided each call: one denied, by its id' );
  is( scalar( () = $root->child('pre.log')->lines ), 4, 'PreToolUse ran for all four' );
  every_call_has_one_result( tool_events($events), 'one tool.call and one tool.result per call' );
};

subtest 'a tool that is not read-only splits the group; a write never runs beside a read' => sub {
  my $root = project();
  my ( $app, $events ) = app_for( $root, script => [
    { tool_calls => [ [ read_file => { path => 'a.txt' } ], [ read_file => { path => 'b.txt' } ],
      [ write_file => { path => 'a.txt', content => "OMEGA\n" } ], [ read_file => { path => 'a.txt' } ],
      [ write_file => { path => 'SLOW.txt', content => "NEVER\n" } ] ] },
    { text => 'done' },
  ] );
  is( '' . $app->run('go'), 'done', 'the run answers' );
  # ADR 0027 section 9: call order is promised for what the model reads, not for the tool.result
  # events, which come in completion order. So the group's two results are compared as a set;
  # outside the group the order is exact.
  my $flow = flow($events);
  is( [ @$flow[ 0, 1 ] ], [ 'call c1', 'call c2' ], 'the two reads began together' );
  is( [ sort @$flow[ 2, 3 ] ], [ 'result c1', 'result c2' ], 'and both ended before the write began' );
  is( [ @$flow[ 4 .. $#$flow ] ], [ 'call c3', 'result c3', 'call c4', 'result c4', 'call c5', 'result c5' ],
    'then the write alone, then the read after it, then the last write' );
  my $results = $app->mock_engine->results;
  my $texts   = texts($app);
  like( $texts->[0], qr/ALPHA/, 'the read before the write sees the old text' );
  ok( !$results->[2]{result}{isError}, 'read-before-write: a.txt was read in the group, so the write goes through' )
    or diag $texts->[2];
  is( $root->child('a.txt')->slurp_utf8, "OMEGA\n", 'and is on disk' );
  like( $texts->[3], qr/OMEGA/, 'the read after the write sees the new text' );
  ok( $app->file_read_state->has_read( $root->child('b.txt')->stringify ), 'the read state has the other file of the group too' );
  ok( $results->[4]{result}{isError}, 'a file no call read is still refused' );
  is( $root->child('SLOW.txt')->slurp_utf8, "SLOW ONE\n", 'and unchanged' );
};

subtest 'a cancel cuts the group: every call that had not ended gets its cancelled result' => sub {
  my $root = project();
  my ( $app, @seen );
  $app = mock_app(
    root            => "$root",
    claude          => 1,
    permission_mode => 'bypassPermissions',
    script          => [
      { tool_calls => [ [ read_file => { path => 'a.txt' } ], [ read_file => { path => 'b.txt' } ], [ grep => { pattern => 'ALPHA' } ] ] },
      { text => 'never' },
    ],
    on_event => sub {
      my ( $type, %p ) = @_;
      push @seen, { type => $type, %p };
      $app->cancel_run if $type eq 'tool.call' && $p{call} eq 'c2';
    },
  );
  my $t0 = time;
  my $outcome = $app->run_prompt( 'go', session => $app->create_session );
  ok( time - $t0 < 10, 'the run ends soon' );
  is( $outcome->{status}, 'cancelled', 'cancelled' );
  is( [ sort map { $_->{call}.' '.( $_->{status} // '' ) } grep { $_->{type} eq 'tool.result' } @seen ],
    [ 'c1 cancelled', 'c2 cancelled', 'c3 cancelled' ], 'all three calls of the group are cut off, none is left without a result' );
  every_call_has_one_result( tool_events( \@seen ), 'one tool.call and one tool.result per call' );
  unlike( join( '', @{ texts($app) } ), qr/ALPHA|BETA/, 'no tool ran' );
};

subtest 'a subagent groups its reads as the main run does' => sub {
  my $root = project();
  my ( $app, $events ) = app_for( $root, script => [
    { tool_calls => [ [ agent => { description => 'd', prompt => 'THE-TASK', subagent_type => 'scribe' } ] ] },
    { tool_calls => [ [ read_file => { path => 'SLOW.txt' } ], [ read_file => { path => 'a.txt' } ] ] },
    { text => 'child done' },
    { text => 'parent done' },
  ] );
  my $session = $app->create_session;
  is( $app->run_prompt( 'go', session => $session )->{response}, 'parent done', 'the run answers' );
  my ($started) = grep { $_->{type} eq 'agent.started' } @$events;
  my $child = $app->session_store->read( $started->{session} );
  is( [ map { $_->{type} =~ s/\Atool\.//r } @{ tool_events( $child->events ) } ], [qw( call call result result )],
    'both reads of the subagent began before either ended' );
  is( $child->unknown_calls, [], 'its journal pairs every call with its result' );
};

subtest 'only raider\'s own read tools: a tool of the same name from another source runs alone' => sub {
  my $root = project();
  my ( $app ) = app_for($root);
  my $tools = $app->raider->async_tools;
  is( [ sort grep { !$tools->{$_}{code} } keys %$tools ], [qw( glob grep list_files read_file web_fetch web_search )],
    'the entries without a handler' );
  ok( !grep( { !$tools->{$_}{concurrent} } qw( glob grep list_files read_file web_fetch web_search ) ), 'all concurrent' );
  ok( !$tools->{$_}, $_.' is no entry' ) for qw( write_file edit_file multi_edit );
  ok( !$tools->{$_}{concurrent}, $_.' is not concurrent' ) for qw( bash bash_output kill_shell send_message );

  # No MCP server is configured, so the clients are those of raider's own servers, in their order.
  my ( $servers, $clients ) = ( $app->_tool_servers, $app->_mcps );
  my %client = map { $servers->[$_]->name => $clients->[$_] } 0 .. $#$servers;
  ok( $app->_serves_read_tools( $client{$_} ), 'a client of '.$_ ) for qw( raider-files raider-search raider-web );
  ok( !$app->_serves_read_tools( $client{'raider-bash'} ), 'not the shell tools\' client' );
  my $foreign = Net::Async::MCP->new( server => MCP::Server->new( name => 'raider-files', version => '1.0' ) );
  $app->loop->add($foreign);
  ok( !$app->_serves_read_tools($foreign), 'not a client the application did not make, whatever its server is called' );
  ok( !$tools->{read_file}{applies}->($foreign), 'so the entry does not apply to it' );
  ok( $tools->{read_file}{applies}->( $client{'raider-files'} ), 'and applies to raider\'s own' );
};

done_testing;
