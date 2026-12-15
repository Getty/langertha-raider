#!/usr/bin/env perl
# ABSTRACT: The ACP live subtest only runs behind TEST_LANGERTHA_LIVE=1 (k236)

use strict;
use warnings;

use Test2::V0;
use Path::Tiny;

# Runs t/42_acp_live.t in a child with a controlled environment and reads its
# TAP. The key is a fake value: if the gate were wrong the child would start a
# hall and fail on the provider, never spend anything.

my $file = path(__FILE__)->parent->child('42_acp_live.t')->stringify;

sub tap_of {
  my (%env) = @_;
  local %ENV = %ENV;
  # No key or switch of the developer's shell may arm the child's live part.
  delete @ENV{ grep { /\ATEST_LANGERTHA_/ || /_API_KEY\z/ || $_ eq 'TEST_LIVE' } keys %ENV };
  @ENV{ keys %env } = values %env;
  open my $fh, '-|', $^X, '-Ilib', '-It/lib', $file
    or die 'cannot run '.$file.': '.$!;
  local $/;
  my $tap = <$fh>;
  close $fh;
  return $tap;
}

my $skip_re = qr/^ok 2 # skip live test: set TEST_LANGERTHA_LIVE=1/m;

for my $case (
  [ 'the generic TEST_LIVE=1 does not arm it', { TEST_LIVE => 1, OPENAI_API_KEY => 'sk-fake-not-a-real-key' } ],
  [ 'TEST_LANGERTHA_LIVE=0 does not arm it',   { TEST_LANGERTHA_LIVE => 0, TEST_LIVE => 1, OPENAI_API_KEY => 'sk-fake-not-a-real-key' } ],
  [ 'TEST_LANGERTHA_LIVE=yes does not arm it', { TEST_LANGERTHA_LIVE => 'yes', OPENAI_API_KEY => 'sk-fake-not-a-real-key' } ],
  [ 'TEST_LANGERTHA_LIVE=1 without a key skips', { TEST_LANGERTHA_LIVE => 1 } ],
  [ 'TEST_LANGERTHA_LIVE=1 with only an everyday OPENAI_API_KEY skips', { TEST_LANGERTHA_LIVE => 1, OPENAI_API_KEY => 'sk-fake-not-a-real-key' } ],
) {
  my ( $name, $env ) = @$case;
  my $tap = tap_of(%$env);
  like( $tap, $skip_re, $name );
  unlike( $tap, qr/hall ACP up/, $name.': no hall was started' );
}

done_testing;
