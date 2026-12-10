#!/usr/bin/env perl
# ABSTRACT: The tracked prompt size counts cache reads and writes the wire leaves out of input_tokens
use strict;
use warnings;
use Test2::V0;
use IO::Async::Loop;
use Langertha::Raider;

# karr k219: the raid takes the size of the last prompt from the provider's
# usage and compacts when it crosses max_context_tokens * threshold. On the
# Anthropic wire input_tokens leaves out the cached part of the prompt
# (cache_read_input_tokens / cache_creation_input_tokens are counted beside it;
# Langertha::Usage records input_includes_cache 0), so with prompt caching on a
# full window looked like a few tokens and nothing was ever compacted. On the
# OpenAI wire the cache counts are a breakdown of prompt_tokens and must not be
# added a second time.

{
  package CacheUsageResp;
  use Moose;
  sub is_success  { 1 }
  sub status_line { '200 OK' }
  sub content     { '' }
  __PACKAGE__->meta->make_immutable;
}

{
  # Duck-typed like t/93_raider_inloop_compaction.t: four turns with one 'noop'
  # tool call each, then the final text; every turn reports the same usage
  # block, given by the test.
  package CacheUsageEngine;
  use Moose;
  use IO::Async::Loop;
  has loop     => (is => 'ro', default => sub { IO::Async::Loop->new });
  has usage    => (is => 'ro', required => 1);
  has turn     => (is => 'rw', default => 0);
  has recorded => (is => 'ro', default => sub { [] });

  sub async_loop  { $_[0]->loop }
  sub mcp_servers { [] }

  sub async_request_f {
    my ( $self ) = @_;
    return $self->loop->delay_future(after => 0)->then_done(CacheUsageResp->new);
  }

  sub build_tool_chat_request {
    my ( $self, $conversation ) = @_;
    push @{$self->recorded}, [ @$conversation ];
    return { request => 1 };
  }

  sub parse_response {
    my ( $self ) = @_;
    my $t = $self->turn + 1;
    $self->turn($t);
    my $has_call = $t <= 4;
    return {
      turn       => $t,
      usage      => { %{$self->usage} },
      tool_calls => $has_call ? [ { name => 'noop', input => {} } ] : [],
      text       => $has_call ? '' : 'Fertig',
    };
  }

  sub response_tool_calls   { $_[1]->{tool_calls} // [] }
  sub response_text_content { $_[1]->{text} // 'final' }
  sub extract_tool_call     { ( $_[1]->{name}, $_[1]->{input} ) }
  sub think_tag_filter      { 0 }
  sub format_tools          { $_[1] }

  sub format_tool_results {
    my ( $self, $data, $results ) = @_;
    my $id = 'c'.$data->{turn};
    return (
      { role => 'assistant', content => '',
        tool_calls => [ { id => $id, type => 'function',
          function => { name => 'noop', arguments => '{}' } } ] },
      { role => 'tool', tool_call_id => $id, content => ( 'RESULT-CHUNK ' x 40 ) },
    );
  }

  __PACKAGE__->meta->make_immutable;
}

# One raid against an engine reporting $usage on every turn, with a budget of
# 1000 tokens: compaction starts above 750 (threshold default 0.75). Returns
# the prompt size the raider tracked and the number of tool results the last
# request still carried (4 when nothing was compacted).
sub raid_with_usage {
  my ( $usage ) = @_;
  my $engine = CacheUsageEngine->new(usage => $usage);
  my $raider = Langertha::Raider->new(
    engine                => $engine,
    no_session_embeddings => 1,
    mission               => 'You are helpful.',
    max_context_tokens    => 1000,
    tools                 => [{
      name => 'noop', description => 'no-op',
      input_schema => { type => 'object', properties => {} },
      code => sub { $_[0]->text_result('ok') },
    }],
  );
  my $result = eval {
    local $SIG{ALRM} = sub { die "TIMEOUT: raid hung\n" };
    alarm 10;
    my $r = $raider->raid('go');
    alarm 0;
    $r;
  };
  my $err = $@;
  alarm 0;
  is($err, '', 'the raid completes');
  is("$result", 'Fertig', 'the raid returns the final text');
  my $last = $engine->recorded->[-1];
  my $tools = grep { ref eq 'HASH' && ( $_->{role} // '' ) eq 'tool' } @$last;
  return ( $raider->_last_prompt_tokens, $tools );
}

subtest 'Anthropic wire: cache reads and writes count towards the prompt size' => sub {
  my ( $tracked, $tools ) = raid_with_usage({
    input_tokens                => 40,
    output_tokens               => 5,
    cache_read_input_tokens     => 600,
    cache_creation_input_tokens => 200,
  });
  is($tracked, 840, 'the tracked prompt is input + cache read + cache write');
  ok($tools < 4, 'the raid compacted: 840 of 1000 tokens is over the threshold')
    or diag 'the last request carried '.$tools.' tool results';
};

subtest 'Anthropic wire without cache counts is taken as it is' => sub {
  my ( $tracked, $tools ) = raid_with_usage({ input_tokens => 700, output_tokens => 5 });
  is($tracked, 700, 'the tracked prompt is input_tokens');
  is($tools, 4, 'nothing compacted under the threshold');
};

subtest 'OpenAI wire: the cached part of prompt_tokens is not counted twice' => sub {
  my ( $tracked, $tools ) = raid_with_usage({
    prompt_tokens         => 700,
    completion_tokens     => 5,
    prompt_tokens_details => { cached_tokens => 600, cache_write_tokens => 90 },
  });
  is($tracked, 700, 'the tracked prompt is prompt_tokens');
  is($tools, 4, 'nothing compacted: 700 of 1000 tokens is under the threshold');
};

subtest 'an Anthropic-spelled usage that counts the cache inside is not counted twice' => sub {
  # What core hands on for a shim whose input_tokens includes the cache reads
  # (core ADR 0031, AKIAnthropic): the canonical input_includes_cache key.
  my ( $tracked, $tools ) = raid_with_usage({
    input_tokens            => 700,
    output_tokens           => 5,
    cache_read_input_tokens => 600,
    input_includes_cache    => 1,
  });
  is($tracked, 700, 'the tracked prompt is input_tokens');
  is($tools, 4, 'nothing compacted under the threshold');
};

done_testing;
