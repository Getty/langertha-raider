package Test::Raider::RecordingPlugin;
# ABSTRACT: A harmless plugin that records its own construction (k239)

use strict;
use warnings;
use Moose;
extends 'Langertha::Plugin';

# Every construction is noted here; a test clears it first. The plugin does
# nothing else: no hook, no request, no file.
our @BUILT;

sub BUILD { push @BUILT, ref $_[0] }

__PACKAGE__->meta->make_immutable;

1;
