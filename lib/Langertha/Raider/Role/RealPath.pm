package Langertha::Raider::Role::RealPath;
# ABSTRACT: Internal role that resolves a path that need not exist yet
our $VERSION = '0.505';
use Moose::Role;
use namespace::autoclean;
use Path::Tiny;

=head1 SYNOPSIS

    # Internal to Langertha-Raider -- no API promise.
    package Langertha::Raider::Context::Memory;
    use Moose;
    with 'Langertha::Raider::Role::RealPath';

    my $real = $self->_real($file);   # a Path::Tiny

=head1 DESCRIPTION

B<Internal module.> Its interface may change without notice.

C<_real> for the readers that compare paths behind symlinks
(L<Langertha::Raider::Context::Layout>, L<Langertha::Raider::Context::Memory>,
L<Langertha::Raider::CLI::Commands>).

=cut

# The real path of $p; for a path that does not exist (yet), the real path
# of its nearest existing ancestor with the rest appended.
sub _real {
  my ( $self, $p ) = @_;
  my $path = path($p)->absolute;
  my @rest;
  until (-e $path || $path->is_rootdir) {
    unshift @rest, $path->basename;
    $path = $path->parent;
  }
  my $real = eval { $path->realpath } // $path;
  return @rest ? $real->child(@rest) : $real;
}

1;
