#!/usr/bin/env perl
# ABSTRACT: a raider on an engine with embeddings ends without losing its session embeddings in flight (k160)

use strict;
use warnings;
use Test2::V0;
use File::Temp qw( tempdir );
use Path::Tiny;
use lib 't/lib';
use Test::Raider::Env qw( clear_engine_env isolate_home startup_window );
isolate_home();
use Test::Raider::StubEngine qw( stub_engine );

clear_engine_env();

# The openai engine embeds every session history entry in the background
# (simple_embedding_f, the stub answers 404). A raider that ends with the
# embedding of its answer still in flight, dropped with it, leaves that async
# sub waking up without its future: Future::AsyncAwait warns "Suspended async
# sub ... lost its returning future" on stderr (k160).
#
# The application's raider and so a subagent's embeds only when a history tool
# is mounted (ADR 0028, k229), which none is today. So the raider is used the
# way the engine API user does: Langertha::Raider on an embedding-capable
# engine, no no_session_embeddings, dropped right after its raid.

my $repo = path(__FILE__)->absolute->parent->parent;
my $root = tempdir(CLEANUP => 1);

my ( $stub, $url ) = stub_engine( noop => {} );
my $out = path($root)->child('out');
my $err = path($root)->child('err');

my $CHILD = <<'PERL';
use strict;
use warnings;
use Langertha::Engine::OpenAI;
use Langertha::Raider;
my $url = shift;
my $raider = Langertha::Raider->new(
  engine => Langertha::Engine::OpenAI->new( api_key => 'test', model => 'stub-model', url => $url ),
  tools  => [ {
    name => 'noop', description => 'no-op',
    input_schema => { type => 'object', properties => {} },
    code => sub { $_[0]->text_result('ok') },
  } ],
);
my $result = $raider->raid('go');
print 'answer: '.$result."\n";
print 'in flight: '.scalar( keys %{ $raider->_pending_embeddings } )."\n";
undef $raider;
IO::Async::Loop->new->delay_future( after => 0.5 )->get;
print "end\n";
PERL

my $pid = fork // die 'fork: '.$!;
unless ($pid) {
  open STDIN,  '<', '/dev/null' or die $!;
  open STDOUT, '>', "$out"      or die $!;
  open STDERR, '>', "$err"      or die $!;
  exec $^X, '-I'.$repo->child('lib'), '-MIO::Async::Loop', '-e', $CHILD, $url;
  die 'exec: '.$!;
}
{
  local $SIG{ALRM} = sub { diag q{the raider did not end within }.startup_window().q{ s (slow start or hang)}; kill KILL => $pid };
  alarm startup_window();
  waitpid $pid, 0;
  alarm 0;
}
my $status = $?;
kill KILL => $stub;
waitpid $stub, 0;

my $stdout = $out->slurp_utf8;
my $stderr = $err->slurp_utf8;
is($status, 0, 'the script exits 0') or diag 'stdout: '.$stdout."\nstderr: ".$stderr;
like($stdout, qr/^answer: done$/m, 'the raid ran to its answer');
like($stdout, qr/^in flight: [1-9]/m, 'an embedding was still in flight when the raider was dropped');
like($stdout, qr/^end$/m, 'and the loop ran on after it');
unlike($stderr, qr/lost its returning future/, 'no async sub lost its future') or diag $stderr;

done_testing;
