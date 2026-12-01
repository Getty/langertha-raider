package Langertha::Raider::Role::HomeDir;
# ABSTRACT: Internal role with the default of a home attribute
our $VERSION = '0.505';
use Moose::Role;
use namespace::autoclean;

=head1 SYNOPSIS

    # Internal to Langertha-Raider -- no API promise.
    package Langertha::Raider::Context::Layout;
    use Moose;
    with 'Langertha::Raider::Role::HomeDir';

    sub home_class { 'Langertha::Raider::Home' }

    has home => ( is => 'ro', isa => 'Maybe[Str]', lazy_build => 1 );

=head1 DESCRIPTION

B<Internal module.> Its interface may change without notice.

The builder of the C<home> attribute that the readers of the user's
directories share (L<Langertha::Raider::Context> and its parts,
L<Langertha::Raider::MCP::Config>): the home directory of the class
C<home_class> names. The consumer declares the attribute and C<home_class>
itself.

=cut

requires 'home_class';

sub _build_home { $_[0]->home_class->home_dir }

1;
