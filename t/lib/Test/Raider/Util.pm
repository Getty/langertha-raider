package Test::Raider::Util;
# ABSTRACT: Small helpers that many raider tests share

use strict;
use warnings;
use Exporter 'import';
use Encode qw( decode_utf8 );
use IO::Async::Loop;
use JSON::MaybeXS ();
use File::Spec;
use Path::Tiny;
use Test2::API qw( context );
use Test2::Tools::Compare qw( is );

our @EXPORT_OK = qw(
  buffer collect events every_call_has_one_result put result_for run_f
  spew_json text_of tmpdir tmp_root
);

=head1 DESCRIPTION

Helpers that were copied from test to test in the same shape. Only what was
the same everywhere lives here; a test that needs a variant (a buffer that
resets on read, a C<put> with a file age) keeps its own.

=func buffer

    my ( $fh, $read ) = buffer();
    print {$fh} "text";
    is $read->(), 'text';

A write handle with the C<:encoding(UTF-8)> layer F<bin/raider> puts on
C<STDOUT>, and a reader that returns everything written so far as
characters. The reader does not reset the buffer.

=cut

sub buffer {
  my $buf = '';
  open my $fh, '>:encoding(UTF-8)', \$buf or die $!;
  return ( $fh, sub { $fh->flush; decode_utf8($buf) } );
}

=func collect

    my @events;
    my $app = mock_app( on_event => collect( \@events ) );

An event callback that pushes C<< { type => $type, %payload } >> onto the
given list.

=cut

sub collect {
  my ( $list ) = @_;
  return sub { my ( $type, %p ) = @_; push @$list, { type => $type, %p } };
}

=func events

    my @events = events($journal_file);

The decoded lines of a JSONL file (a session journal), in file order.

=cut

my $JSON = JSON::MaybeXS->new( utf8 => 1 );

sub events { map { $JSON->decode($_) } path( $_[0] )->lines_raw({ chomp => 1 }) }

=func every_call_has_one_result

    every_call_has_one_result( \@events, 'one result per call' );

Passes when every C<tool.call> event has exactly one C<tool.result> with the
same C<call>, and no result is without its call.

=cut

sub every_call_has_one_result {
  my ( $events, $label ) = @_;
  my $ctx = context();
  my %n;
  $n{ $_->{call} }{ $_->{type} }++ for @$events;
  my $ok = is \%n, { map { $_ => { 'tool.call' => 1, 'tool.result' => 1 } } keys %n }, $label;
  $ctx->release;
  return $ok;
}

=func put

    my $file = put( $base, 'sub/dir/file.md', $text );

Writes C<$text> (UTF-8) to C<$rel> below C<$base>, creating the directories
on the way, and returns the file as a L<Path::Tiny>.

=cut

sub put {
  my ( $base, $rel, $text ) = @_;
  my $f = path($base)->child($rel);
  $f->parent->mkpath;
  $f->spew_utf8($text);
  return $f;
}

=func result_for

    my $result = result_for( $engine, $wire_id );

The result the model got for the tool call with wire id C<$wire_id>, from a
scripted engine that keeps what C<format_tool_results> was handed in
C<captured>.

=cut

sub result_for {
  my ( $engine, $id ) = @_;
  my ( $r ) = grep { $_->{tool_call}{id} eq $id } @{ $engine->captured };
  return $r && $r->{result};
}

=func run_f

    my $result = run_f( $raider->raid_f('go') );

Runs the future on the L<IO::Async::Loop> (C<< IO::Async::Loop->new >> hands
out the one loop of the process, the same the test built its raider on) and
returns its result. A future still pending after 10 seconds dies with
C<TIMEOUT: raid hung>, so a hang fails the test instead of CI.

=cut

sub run_f {
  my ( $f ) = @_;
  my $loop = IO::Async::Loop->new;
  my $ok = eval {
    local $SIG{ALRM} = sub { die "TIMEOUT: raid hung\n" };
    alarm 10;
    $loop->await($f);
    alarm 0;
    1;
  };
  alarm 0;
  die $@ unless $ok;
  return $f->get;
}

=func spew_json

    spew_json( $file, { enabledPlugins => {} } );

Writes C<$data> as canonical UTF-8 JSON to C<$file>, creating its directory.

=cut

my $CANONICAL = JSON::MaybeXS->new( canonical => 1, utf8 => 1 );

sub spew_json {
  my ( $file, $data ) = @_;
  path($file)->parent->mkpath;
  path($file)->spew_raw( $CANONICAL->encode($data) );
}

=func text_of

    is text_of($message), 'the text';

The text of a message or tool result: its C<content> when that is a string,
otherwise the C<text> of all content blocks joined.

=cut

sub text_of {
  my ( $m ) = @_;
  my $c = $m->{content};
  return ref $c ? join( '', map { $_->{text} // '' } @$c ) : $c // '';
}

=func tmp_root

    my $root = tmp_root();

The directory test temporaries are made in: C<< File::Spec->tmpdir >>
(C<$TMPDIR>), unless that lies below the person's real home or the home
the process started with, then F</tmp>, then F</var/tmp>. Code that walks from a
project directory up to F</> (the C<.mcp.json> walk, the F<CLAUDE.md> and
F<.claude> walk) must never reach the real home's files, whatever C<TMPDIR>
says. Dies when no candidate is outside the home. The home is read when this
module loads, so a later C<isolate_home> does not hide it.

Loading this module also sets C<$ENV{TMPDIR}> to this directory, so a plain
C<File::Temp::tempdir> or C<< Path::Tiny->tempdir >> in the test, and child
processes, are covered too.

=cut

my @REAL_HOMES = do {
  my %seen;
  grep { !$seen{$_}++ }
    map { path($_)->realpath->stringify }
    grep { defined && length && -d }
    ( $ENV{HOME}, ( getpwuid($<) )[7] );
};

sub tmp_root {
  for my $cand ( File::Spec->tmpdir, '/tmp', '/var/tmp' ) {
    next unless -d $cand;
    my $real = path($cand)->realpath;
    next if grep { $real eq $_ or $_->subsumes($real) } map { path($_) } @REAL_HOMES;
    return $real->stringify;
  }
  die 'no temporary directory outside the real home';
}

# Central measure: every plain File::Temp / Path::Tiny->tempdir in a test that
# loads this module (or Test::Raider::Env, or a fake that uses it), and every
# child process it starts, lands outside the real home as well.
$ENV{TMPDIR} = tmp_root();

=func tmpdir

    my $root = tmpdir();

A fresh temporary directory as a realpath'd L<Path::Tiny>, made below
L</tmp_root> so no ancestor walk leaves the test's own tree for the real
home. The directory is removed at process exit: the helper keeps the
C<Path::Tiny> object (and with it the cleanup) alive in a file-scoped list, so
a test does not have to hold it.

=cut

my @TMPDIRS;

sub tmpdir {
  my $dir = Path::Tiny->tempdir( DIR => tmp_root() );
  push @TMPDIRS, $dir;
  return $dir->realpath;
}


1;
