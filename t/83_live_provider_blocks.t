#!/usr/bin/env perl
# ABSTRACT: Live provider blocks report errors without stopping later providers

use strict;
use warnings;

use Test2::V0;
use Test2::API qw( intercept );
use Future;
use Path::Tiny;

use lib 't/lib';
use Test::Raider::Live qw( run_provider_block_f );

subtest 'a failed provider records a test failure and later providers run' => sub {
  my @ran;
  my $events = intercept {
    run_provider_block_f(
      name => 'broken',
      run  => sub {
        push @ran, 'broken';
        return Future->fail('request failed: 401 invalid key');
      },
      on_error => sub {
        my ( $name, $error ) = @_;
        fail($name.' request failed: '.$error);
        diag($name.' error: '.$error);
      },
    )->get;

    run_provider_block_f(
      name => 'working',
      run  => sub {
        push @ran, 'working';
        return Future->done;
      },
      on_error => sub {
        fail($_[0].' request failed: '.$_[1]);
      },
    )->get;
  };

  is( \@ran, [qw( broken working ) ], 'the later provider block runs after the failed request' );
  my @failures = grep { !$_->pass } @{ $events->asserts };
  is(scalar @failures, 1, 'the failed request emits one failing test assertion');
  like($failures[0]->name, qr/\Abroken request failed: request failed: 401 invalid key/, 'the failing assertion names the provider and request error');
};

subtest 'a provider block that throws synchronously is a failure too' => sub {
  my @ran;
  my $events = intercept {
    run_provider_block_f(
      name => 'thrower',
      run  => sub { die "boom\n" },
      on_error => sub { fail($_[0].' request failed: '.$_[1]) },
    )->get;
    push @ran, 'after';
  };
  is( \@ran, ['after'], 'the caller carries on after a synchronous throw' );
  is( scalar( grep { !$_->pass } @{ $events->asserts } ), 1, 'the throw emits one failing assertion' );
};

my $live = path('t/82_live_raider.t')->slurp_utf8;

subtest 't/82 counts provider errors instead of only diagnosing them' => sub {
  unlike( $live, qr/eval\s*\{\s*\n\s*await test_raider/, 'no provider block wraps its request in a bare eval' );
  unlike( $live, qr/diag\s+"\w+ error: \$\@"/, 'no provider block merely diag()s the caught error' );
  my $uses = () = $live =~ /await test_provider\(/g;
  is( $uses, 6, 'all six provider blocks go through run_provider_block_f' );
};

subtest 't/82 pins no retired Scaleway model (k234)' => sub {
  my ($block) = $live =~ /(if \(\$ENV\{TEST_LANGERTHA_SCALEWAY_API_KEY\}\) \{.*?\n  \})/s;
  ok( $block, 'found the Scaleway block' ) or return;
  unlike( $block, qr/llama-3\.1-8b-instruct/, 'the Scaleway block does not pin the EOL model' );
  unlike( $block, qr/\bmodel\s*=>/, 'the Scaleway block pins no model, like core\'s own live tests: the engine default applies' );
  unlike( $live, qr/llama-3\.1-8b-instruct/, 'the EOL model is named nowhere in t/82' );
};

subtest 'the Scaleway engine default is not the retired model' => sub {
  require Langertha::Engine::Scaleway;
  my $default = Langertha::Engine::Scaleway->new( api_key => 'fake' )->default_model;
  isnt( $default, 'llama-3.1-8b-instruct', 'core retired llama-3.1-8b-instruct' );
};

done_testing;
