package Langertha::Raider::SkillResolver::Sources::Config;
# ABSTRACT: Internal reader of the skill sources and skill entries the skilletor.json files declare
our $VERSION = '0.505';
use Moose;
use namespace::autoclean;
use Carp qw( croak );
use JSON::MaybeXS ();
use Path::Tiny;

=head1 SYNOPSIS

    # Internal to Langertha-Raider -- no API promise.
    my $config = Langertha::Raider::SkillResolver::Sources::Config->new(
      claude_dir  => "$home/.claude",
      project_dir => $root,
    );                                     # croaks on a file it cannot read
    for my $scope ( $config->scopes ) {    # user first, then project
      # { scope, sources => { NAME => SOURCE }, skills => [ ENTRY ],
      #   wildcards => [ ENTRY ], bundles => [ ENTRY ] }
    }

=head1 DESCRIPTION

B<Internal module.> Its interface may change without notice.

What L<Langertha::Raider::SkillResolver::Sources> reads of the files the
skilletor command keeps -- C<E<lt>claude_dirE<gt>/skilletor.json> (the
user scope), the project's F<.claude/skilletor.json> and
F<.claude/skilletor.local.json> (the project scope): the C<sources> and
the skill entries of C<install> (C<skills> and C<bundles>). Everything
else in them (agents, rules, vars, targets, ...) is the skilletor
command's and not read here. It follows skilletor's own rules (taken over
from the retired Perl library, release 0.008000):

=over

=item * B<Scopes.> The user scope sees the user file's sources alone; the
project scope the project file's, overlaid per field by the user file's,
then the local file's. C<"ref": null> in a file drops the C<ref> of the
files below it. A source entry without C<git>, C<url> or C<local> only
changes C<ref> or C<path> of one another file defines; in the user scope
it is no source.

=item * B<Origins.> Each backend field remembers where it came from --
C<project> for the project file, C<user> for the user and the local file
-- which is what trust is checked against.

=item * B<Entries.> C<[skill:]NAME@SOURCE> in C<install.skills>; a name
holding C<*> is a pattern (a wildcard). C<[bundle:]NAME@SOURCE> in
C<install.bundles>. The last C<@> splits name and source. An entry naming a
source the scope does not have is an error.

=back

A file that cannot be read or parsed croaks with the file name and why; a
missing file is an empty one. Nothing is written.

=attr claude_dir

The user's Claude Code directory, where the user file lies. Required.

=attr home

The user's home directory, or C<undef>: then the directory L</claude_dir>
lies in stands for it.

=attr project_dir

The project directory (where F<.claude/> lies), or C<undef> for the user
scope alone. The home directory itself is no project.

=cut

has claude_dir => (
  is       => 'ro',
  isa      => 'Str',
  required => 1,
);

has home => (
  is  => 'ro',
  isa => 'Maybe[Str]',
);

has project_dir => (
  is  => 'ro',
  isa => 'Maybe[Str]',
);

=method files

The files read, as strings: the user file, then -- with a project scope --
the project and the local file. Whether they exist or not.

=cut

sub files {
  my ( $self ) = @_;
  my @files = ( path( $self->claude_dir )->child('skilletor.json') );
  push @files, map { path( $self->project_dir )->child( '.claude', $_ ) } qw( skilletor.json skilletor.local.json )
    if $self->has_project;
  return map { $_->stringify } @files;
}

=method has_project

True when there is a project scope: a L</project_dir> that is not the
home directory (L</home>, else the directory L</claude_dir> lies in), as
the skilletor command decides it.

=cut

sub has_project {
  my ( $self ) = @_;
  my $p = $self->project_dir;
  return 0 unless defined $p && length $p;
  my $home = defined $self->home && length $self->home ? path( $self->home ) : path( $self->claude_dir )->parent;
  my ( $a, $b ) = map { my $r = eval { $_->realpath }; defined $r ? "$r" : $_->absolute->stringify } path($p), $home;
  return $a eq $b ? 0 : 1;
}

=method scopes

The scopes, C<user> first, then C<project> when there is one:

    { scope     => 'user' | 'project',
      sources   => { NAME => { name, git?, ref?, url?, local?, path?,
                               origins => { git|url|local => 'user'|'project' } } },
      skills    => [ { name, source, raw } ],        # explicit entries
      wildcards => [ { pattern, source, raw } ],
      bundles   => [ { name, source, raw } ] }

Croaks on the first file that cannot be read.

=cut

has _scopes => (
  is         => 'ro',
  isa        => 'ArrayRef',
  init_arg   => undef,
  lazy_build => 1,
);

sub scopes { @{ $_[0]->_scopes } }

sub BUILD { $_[0]->_scopes }

sub _build__scopes {
  my ( $self ) = @_;
  my ( $user_path, $project_path, $local_path ) = $self->files;
  my $user = $self->_read($user_path);
  my $user_sources = $self->_sources( $user, $user_path, 'user' );

  # The user scope: a user entry without a backend is no source of its own.
  my %user_only = map { ( $_ => $user_sources->{$_} ) } grep { $self->_has_backend( $user_sources->{$_} ) } keys %$user_sources;
  my @scopes = ( $self->_scope( user => \%user_only, [ [ $user, $user_path ] ] ) );
  return \@scopes unless $self->has_project;

  my $project = $self->_read($project_path);
  my $local   = $self->_read($local_path);
  my %merged;
  for my $layer (
    [ $project, $self->_sources( $project, $project_path, 'project' ) ],
    [ $user,    $user_sources ],
    [ $local,   $self->_sources( $local, $local_path, 'user' ) ],
  ) {
    my ( $raw, $sources ) = @$layer;
    for my $name ( sort keys %$sources ) {
      $merged{$name} = $self->_merge_source( $merged{$name}, $sources->{$name}, $self->_null_ref( $raw, $name ) );
    }
  }
  push @scopes, $self->_scope( project => \%merged, [ [ $project, $project_path ], [ $local, $local_path ] ] );
  return \@scopes;
}

sub _json { JSON::MaybeXS->new( utf8 => 1, canonical => 1 ) }

sub _fail {
  my ( $self, $message ) = @_;
  croak $message."\n";
}

# One file as a hash; a missing file is an empty one.
sub _read {
  my ( $self, $file ) = @_;
  my $p = path($file);
  return {} unless -e $p;
  $self->_fail( $file.': cannot read config (a directory)' ) if -d $p;
  my $bytes = eval { $p->slurp_raw };
  $self->_fail( $file.': cannot read config ('.$self->_one_line($@).')' ) unless defined $bytes;
  my $data = eval { $self->_json->decode($bytes) };
  $self->_fail( $file.': invalid JSON ('.$self->_one_line($@).')' ) if $@;
  $self->_fail( $file.': top level must be a JSON object' ) unless ref $data eq 'HASH';
  return $data;
}

sub _one_line {
  my ( $self, $error ) = @_;
  my ( $text ) = split /\n/, "$error";
  $text //= '';
  $text =~ s/ at \S+ line \d+\.?\z//;
  return $text;
}

sub _object {
  my ( $self, $data, $key, $file, $where ) = @_;
  return {} unless exists $data->{$key};
  my $value = $data->{$key};
  $self->_fail( $file.': '.$where.' must be an object' ) unless ref $value eq 'HASH';
  return $value;
}

sub _has_backend {
  my ( $self, $src ) = @_;
  return ( exists $src->{git} || exists $src->{url} || exists $src->{local} ) ? 1 : 0;
}

sub _sources {
  my ( $self, $data, $file, $origin ) = @_;
  my $raw = $self->_object( $data, 'sources', $file, 'sources' );
  my %out;
  for my $name ( sort keys %$raw ) {
    my $at  = $file.': sources.'.$name;
    my $def = $raw->{$name};
    $self->_fail( $at.' must be an object' ) unless ref $def eq 'HASH';
    my %src = ( name => $name, origins => {} );
    for my $key (qw( git url local ref )) {
      next unless exists $def->{$key};
      next if $key eq 'ref' && !defined $def->{ref};    # "ref": null unsets, see _null_ref
      my $value = $def->{$key};
      $self->_fail( $at.'.'.$key.' must be a non-empty string' ) unless defined $value && !ref $value && length $value;
      $src{$key} = $value;
      $src{origins}{$key} = $origin unless $key eq 'ref';
    }
    if ( exists $def->{path} ) {
      my $value = $def->{path};
      my @list  = ref $value eq 'ARRAY' ? @$value : ($value);
      $self->_fail( $at.'.path must be a string or an array of strings' )
        if !@list || grep { !defined $_ || ref $_ || !length $_ } @list;
      $src{path} = \@list;
    }
    $out{$name} = \%src;
  }
  return \%out;
}

sub _null_ref {
  my ( $self, $data, $name ) = @_;
  my $def = ref $data->{sources} eq 'HASH' ? $data->{sources}{$name} : undef;
  return ( ref $def eq 'HASH' && exists $def->{ref} && !defined $def->{ref} ) ? 1 : 0;
}

# The fields of $incoming over $base: each backend field with its origin; ref and path whole.
sub _merge_source {
  my ( $self, $base, $incoming, $unset_ref ) = @_;
  my %merged = %{ $base // $incoming };
  $merged{origins} = { %{ $base ? $base->{origins} : {} } };
  if    ( exists $incoming->{ref} ) { $merged{ref} = $incoming->{ref} }
  elsif ($unset_ref)                { delete $merged{ref} }
  $merged{path} = $incoming->{path} if exists $incoming->{path};
  for my $kind (qw( git url local )) {
    next unless exists $incoming->{$kind};
    $merged{$kind} = $incoming->{$kind};
    $merged{origins}{$kind} = $incoming->{origins}{$kind};
  }
  return \%merged;
}

# A scope: its sources and the skill entries of its files.
sub _scope {
  my ( $self, $scope, $sources, $files ) = @_;
  my %out = ( scope => $scope, sources => $sources, skills => [], wildcards => [], bundles => [] );
  for my $f (@$files) {
    my ( $data, $file ) = @$f;
    my $install = $self->_object( $data, 'install', $file, 'install' );
    for my $key (qw( skills bundles )) {
      next unless exists $install->{$key};
      my $list = $install->{$key};
      $self->_fail( $file.': install.'.$key.' must be an array' ) unless ref $list eq 'ARRAY';
      for my $i ( 0 .. $#$list ) {
        my $where = 'install.'.$key.'['.$i.']';
        my $entry = $self->_entry( $list->[$i], $key eq 'skills' ? 'skill' : 'bundle', $file, $where );
        $self->_fail( $file.': '.$scope.' install "'.$entry->{raw}.'" references unknown source "'.$entry->{source}.'"' )
          unless $sources->{ $entry->{source} };
        if    ( $key eq 'bundles' )         { push @{ $out{bundles} }, $entry }
        elsif ( index( $entry->{name}, '*' ) >= 0 ) {
          push @{ $out{wildcards} }, { pattern => $entry->{name}, source => $entry->{source}, raw => $entry->{raw} };
        }
        else { push @{ $out{skills} }, $entry }
      }
    }
  }
  return \%out;
}

# `[type:]name@source`: the last `@` splits; a type prefix must be the list's.
sub _entry {
  my ( $self, $raw, $type, $file, $where ) = @_;
  $self->_fail( $file.': '.$where.' must be a string' ) unless defined $raw && !ref $raw;
  my $at = rindex $raw, '@';
  $self->_fail( $file.': '.$where.' "'.$raw.'" must be name@source' ) if $at <= 0 || $at == length($raw) - 1;
  my $name  = substr $raw, 0, $at;
  my $colon = index $name, ':';
  if ( $colon != -1 ) {
    my $prefix = substr $name, 0, $colon;
    $self->_fail( $file.': '.$where.' "'.$raw.'" declares type "'.$prefix.'" but is under '.$type.'s' ) if $prefix ne $type;
    $name = substr $name, $colon + 1;
  }
  $self->_fail( $file.': '.$where.' "'.$raw.'" has an empty name' ) unless length $name;
  return { name => $name, source => substr( $raw, $at + 1 ), raw => $raw };
}

__PACKAGE__->meta->make_immutable;

1;

=seealso

=over

=item * L<Langertha::Raider::SkillResolver::Sources>

=item * L<Langertha::Raider::SkillResolver::Sources::Tree>

=back

=cut
