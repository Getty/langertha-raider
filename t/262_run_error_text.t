#!/usr/bin/env perl
# ABSTRACT: the error a person sees after a failed model call carries no Perl "at FILE line N." suffix (k223 item 6)
use strict;
use warnings;
use Test2::V0;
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
isolate_home();

# run.finished (and so the --json / --stream-json document) carries the error
# text of the run. A Langertha::Error stringifies with the croak position
# appended; that position is for the developer, not for the person.
sub failed_run {
  my ( $script, %args ) = @_;
  my $app = mock_app( root => '' . Path::Tiny->tempdir->realpath, script => $script, %args );
  my $end = $app->run_prompt('go');
  return $end;
}

subtest 'a non-retryable model error: no Perl position in the text' => sub {
  my $end = failed_run([ { error => [ 400, 'the provider refused' ] } ]);
  is $end->{status}, 'failed', 'the run failed';
  is $end->{reason}, 'engine_error', 'as an engine error';
  like $end->{error}, qr/the provider refused/, 'the provider message is in the text';
  unlike $end->{error}, qr/ at \S+ line \d+\.?\s*\z/, 'the text does not end with "at FILE line N."';
  unlike $end->{error}, qr/\.pm line \d+/, 'and names no module line anywhere';
};

subtest 'retries used up: the last error, no Perl position either' => sub {
  my $end = failed_run([ ( { error => [ 503, 'still busy' ] } ) x 3 ], max_retries => 1, retry_base_delay => 0.01);
  is $end->{reason}, 'engine_error', 'engine error after the retries';
  like $end->{error}, qr/still busy/, 'the last error is shown';
  unlike $end->{error}, qr/ line \d+/, 'with no "at FILE line N."';
};

done_testing;
