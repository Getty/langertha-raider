package Langertha::Raider::Role::HomeDir;
# ABSTRACT: Internal role with the defaults of the home and claude_home attributes
our $VERSION = '0.505';
use Moose::Role;
use namespace::autoclean;

=head1 SYNOPSIS

    # Internal to Langertha-Raider -- no API promise.
    package Langertha::Raider::Context::Layout;
    use Moose;
    with 'Langertha::Raider::Role::HomeDir';

    sub home_class { 'Langertha::Raider::Home' }

    has home        => ( is => 'ro', isa => 'Maybe[Str]', lazy_build => 1 );
    has claude_home => ( is => 'ro', isa => 'Maybe[Str]', lazy_build => 1 );

=head1 DESCRIPTION

B<Internal module.> Its interface may change without notice.

The builders of the C<home> and C<claude_home> attributes that the readers
of the user's directories share (L<Langertha::Raider::Context> and its
parts, L<Langertha::Raider::MCP::Config>): the home directory of the class
C<home_class> names, and the Claude Code directory of that home. The
consumer declares the attributes and C<home_class> itself.

The C<claude_home> default is C<undef> when C<home> is C<undef> and
C<$ENV{CLAUDE_CONFIG_DIR}> is not set, so an explicit C<< home => undef >>
never falls back to the real home. A consumer with a different default
defines its own C<_build_claude_home>, which wins over the role's.

=cut

requires 'home_class';

sub _build_home { $_[0]->home_class->home_dir }

sub _build_claude_home {
  my ( $self ) = @_;
  return unless defined $self->home || length( $ENV{CLAUDE_CONFIG_DIR} // '' );
  my $dir = $self->home_class->claude_home($self->home);
  return defined $dir ? $dir->stringify : undef;
}

1;
