package Langertha::Raider::SkillResolver::Sources;
# ABSTRACT: Internal skill resolver over the skill sources skilletor.json declares, read without installing
our $VERSION = '0.505';
use Moose;
use namespace::autoclean;
use Carp qw( croak );
use Digest::SHA qw( sha256_hex );
use Encode ();
use JSON::MaybeXS ();
use Path::Tiny;
use Langertha::Raider::SkillResolver::Sources::Config;
use Langertha::Raider::SkillResolver::Sources::Tree;

=head1 SYNOPSIS

    # Internal to Langertha-Raider -- no API promise.
    my $r = Langertha::Raider::SkillResolver::Sources->new(
      home        => $context->home,
      claude_dir  => $context->claude_home,   # optional: default <home>/.claude
      project_dir => $context->layout->project_dir->stringify,
    );
    my $skill = $r->resolve('perl-moo');
    # { name => 'perl-moo', dir => '.../cache/<hash>/skills/perl-moo',
    #   file => '.../SKILL.md', via => 'skilletor:shared' }  or undef
    my $why = $r->why_unresolved('perl-moo');   # 'skilletor: ...' or undef

=head1 DESCRIPTION

B<Internal module.> Its interface may change without notice.

The second resolver of L<Langertha::Raider::SkillResolver> (ADR 0020
E<sect>6), asked only for the names the skill catalogue does not know: a
skill one of the F<skilletor.json> files declares --
C<~/.claude/skilletor.json>, the project's F<.claude/skilletor.json> and
F<.claude/skilletor.local.json> -- read straight from its source, without
installing it. The files are the skilletor command's; this resolver reads
them by skilletor's rules (L<Langertha::Raider::SkillResolver::Sources::Config>,
L<Langertha::Raider::SkillResolver::Sources::Tree>), carried over from the
retired Perl library (Skilletor 0.008000) as far as finding a skill goes.

=over

=item * B<Read only.> A source is read where it lies: a C<local> directory
as it is, a C<git> or C<url> source from the checkout the skilletor command
keeps in its shared cache (F<~/.claude/skilletor/cache/E<lt>hashE<gt>>,
named as skilletor names it). Nothing is fetched, nothing is written, no
program is started: keeping the cache filled and current is the skilletor
command's job (C<skilletor sync>). A source with no checkout there does not
resolve, with the reason.

=item * B<Trust.> A source a project file brings in is read only when
skilletor trusts it (its F<~/.claude/skilletor/trust.json> names that
source with the backend in use); one from the user's own files is trusted.

=item * B<Which declaration.> The user scope first, then the project scope,
as Claude Code's skills go. In a scope an explicit entry
(C<NAME@SOURCE>) wins; else the wildcards and bundles of the scope that
offer the name -- from one source, or the name is skipped. A bundle's
entries that name another source are not followed.

=item * B<Lazy.> Without any of the three files nothing is read. The files
are read at the first name the catalogue misses; each name is answered
once.

=item * B<Never fatal.> A templated skill (C<.njk>, which raider does not
render), a broken F<skilletor.json>, a source that is not trusted or not
in the cache, a symlink in a source: the name does not resolve, and
L</why_unresolved> says why, prefixed C<skilletor:>.

=back

The user file, skilletor's state and its cache are found in L</claude_dir>
-- the person's C<$CLAUDE_CONFIG_DIR> when the context has one, as the
skilletor command takes it, else C<home>/F<.claude>.

=attr home

The user's home directory. Required. A leading C<~> of a C<local> source
is this directory, also when L</claude_dir> lies elsewhere, as the
skilletor command expands it.

=attr project_dir

The project directory (where F<.claude/> lies), or C<undef> for the user
scope alone.

=cut

has home => (
  is       => 'ro',
  isa      => 'Str',
  required => 1,
);

has project_dir => (
  is  => 'ro',
  isa => 'Maybe[Str]',
);

=attr claude_dir

The Claude Code directory: the user file, skilletor's state and cache.
L<Langertha::Raider::Context> passes its C<claude_home> (the person's
C<$CLAUDE_CONFIG_DIR>, else F<~/.claude>); default C<home>/F<.claude>.

=cut

has claude_dir => (
  is         => 'ro',
  isa        => 'Str',
  lazy_build => 1,
);

sub _build_claude_dir { path( $_[0]->home )->child('.claude')->stringify }

=method config_class

L<Langertha::Raider::SkillResolver::Sources::Config>.

=method tree_class

L<Langertha::Raider::SkillResolver::Sources::Tree>.

=cut

sub config_class { 'Langertha::Raider::SkillResolver::Sources::Config' }
sub tree_class   { 'Langertha::Raider::SkillResolver::Sources::Tree' }

=method config_files

The F<skilletor.json> files that exist, as strings.

=method has_config

True when L</config_files> names one: only then is anything read.

=cut

sub config_files {
  my ( $self ) = @_;
  my @files = ( path( $self->claude_dir )->child('skilletor.json') );
  push @files, map { path( $self->project_dir )->child( '.claude', $_ ) } qw( skilletor.json skilletor.local.json )
    if defined $self->project_dir;
  return map { $_->stringify } grep { -f $_ } @files;
}

sub has_config { scalar( () = $_[0]->config_files ) ? 1 : 0 }

=attr config

The L</config_class> object, read at the first name asked for (croaks on
a file it cannot read; L</resolve> turns that into the reason of every
name). The predicate C<has_config_read> says whether it was read.

=cut

has config => (
  is        => 'ro',
  init_arg  => undef,
  lazy      => 1,
  builder   => '_build_config',
  predicate => 'has_config_read',
);

sub _build_config {
  my ( $self ) = @_;
  return $self->config_class->new(
    home        => $self->home,
    claude_dir  => $self->claude_dir,
    project_dir => $self->project_dir,
  );
}

=method resolve

    my $skill = $r->resolve('perl-moo');

C<< { name, dir, file, via } >> -- C<via> is C<skilletor:E<lt>sourceE<gt>>
-- of the skill a F<skilletor.json> declares under that name, or C<undef>.

=cut

sub resolve {
  my ( $self, $name ) = @_;
  my $answer = $self->_answer($name) or return;
  my $rec = $answer->{rec} or return;
  return { name => $name, dir => $rec->{dir}, file => $rec->{file}, via => 'skilletor:'.$rec->{source} };
}

=method why_unresolved

    my $reason = $r->why_unresolved('tpl');
    # 'skilletor: tpl@shared is a template, which raider does not render ...'

Why a name a F<skilletor.json> declares (or that broke the reading) does
not resolve, or C<undef> when there is nothing to say -- no config, or a
name nobody declares.

=cut

sub why_unresolved {
  my ( $self, $name ) = @_;
  my $answer = $self->_answer($name) or return;
  return if $answer->{rec};
  return $answer->{reason};
}

# Per name: { rec } when it resolved, { reason } (maybe undef) when not.
has _answers => ( is => 'ro', isa => 'HashRef', init_arg => undef, default => sub { {} } );

# Per scope and source: { tree } or { error }.
has _trees => ( is => 'ro', isa => 'HashRef', init_arg => undef, default => sub { {} } );

sub _answer {
  my ( $self, $name ) = @_;
  return unless defined $name && length $name;
  return unless $self->has_config;
  return $self->_answers->{$name} //= $self->_lookup($name);
}

sub _lookup {
  my ( $self, $name ) = @_;
  my $config = eval { $self->config };
  return { reason => 'skilletor: '.$self->_one_line($@) } unless $config;
  my $reason;
  for my $scope ( $config->scopes ) {
    my $answer = $self->_lookup_in( $scope, $name );
    return $answer if $answer->{rec};
    $reason //= $answer->{reason};
  }
  return { reason => $reason };
}

# A name in one scope: its explicit entry, else what the wildcards and bundles offer.
sub _lookup_in {
  my ( $self, $scope, $name ) = @_;
  my $key = lc $name;
  my ($entry) = grep { lc $_->{name} eq $key } @{ $scope->{skills} };
  return $self->_serve( $scope, $entry->{source}, $entry->{name} ) if $entry;

  my %offered;    # source => [ name as the source spells it ]
  my $offer = sub {
    my ( $source, @names ) = @_;
    for my $n ( grep { lc $_ eq $key } @names ) {
      push @{ $offered{$source} }, $n unless grep { $_ eq $n } @{ $offered{$source} // [] };
    }
  };
  for my $w ( @{ $scope->{wildcards} } ) {
    my $tree = $self->_tree( $scope, $w->{source} )->{tree} or next;
    $offer->( $w->{source}, eval { $tree->matching( $w->{pattern} ) } );
  }
  for my $b ( @{ $scope->{bundles} } ) {
    my $tree = $self->_tree( $scope, $b->{source} )->{tree} or next;
    my @entries = eval { $tree->bundle_skills( $b->{name} ) };
    $offer->( $b->{source}, eval { map { $tree->matching($_) } @entries } );
  }
  my @sources = sort keys %offered;
  return {} unless @sources;
  return { reason => 'skilletor: skill "'.$name.'" offered by '.join( ' and ', @sources ).'; skipped' } if @sources > 1;
  my @names = grep { /\A[A-Za-z0-9._\-]+\z/ } @{ $offered{ $sources[0] } };
  return {} unless @names;
  return $self->_serve( $scope, $sources[0], $names[0] );
}

# The skill $name of source $source in $scope: { rec } or { reason }.
sub _serve {
  my ( $self, $scope, $source, $name ) = @_;
  my $t = $self->_tree( $scope, $source );
  return { reason => 'skilletor: '.$t->{error} } unless $t->{tree};
  my $skill = eval { $t->{tree}->skill($name) };
  return { reason => 'skilletor: '.$self->_one_line($@) } if $@;
  return { reason => 'skilletor: item not found in source '.$source.': skill '.$name } unless $skill;
  return { reason => 'skilletor: '.$skill->{error} } if defined $skill->{error};
  return { reason => 'skilletor: '.$name.'@'.$source.' is a template, which raider does not render (skilletor sync installs it rendered)' }
    if $skill->{template};
  return { rec => { %$skill, source => $source } };
}

# The tree of a source in a scope, once: { tree } or { error }.
sub _tree {
  my ( $self, $scope, $source ) = @_;
  return $self->_trees->{ $scope->{scope}.'/'.$source } //= do {
    my $tree = eval { $self->_open_tree( $scope, $source ) };
    $tree ? { tree => $tree } : { error => $self->_one_line($@) };
  };
}

sub _open_tree {
  my ( $self, $scope, $name ) = @_;
  my $src = $scope->{sources}{$name} or croak 'unknown source: '.$name."\n";
  my $backend = $self->backend($src);
  croak 'source "'.$name.'" is not trusted -- run: skilletor trust '.$name."\n" unless $self->is_trusted( $name, $backend );
  my $dir = $self->checkout($backend);
  unless ( defined $dir ) {
    croak 'source '.$name.': local source directory does not exist: '.$backend->{address}."\n" if $backend->{kind} eq 'local';
    croak 'source "'.$name.'" is not in the cache -- run: skilletor sync'."\n";
  }
  return $self->tree_class->new( dir => $dir, source => $name, ( $backend->{path} ? ( paths => $backend->{path} ) : () ) );
}

=method backend

    my $b = $r->backend($source);
    # { kind => 'local' | 'git' | 'url', address, origin => 'user' | 'project', ref?, path? }

The backend skilletor uses for a source (author mode): its C<local>
directory when that exists (the real path), else its C<git>, else its
C<url>; a C<local> alone whose directory is missing stays C<local>. A
leading C<~> of C<local> is the home; a relative one is taken from the
working directory, as skilletor takes it.

=cut

sub backend {
  my ( $self, $src ) = @_;
  my $origin = sub { $src->{origins}{ $_[0] } // 'project' };
  my %b;
  my $local = exists $src->{local} ? $self->_local_dir( $src->{local} ) : undef;
  if    ( $local && $local->{exists} ) { %b = ( kind => 'local', address => $local->{path}, origin => $origin->('local') ) }
  elsif ( exists $src->{git} ) {
    %b = ( kind => 'git', address => $src->{git}, origin => $origin->('git') );
    $b{ref} = $src->{ref} if exists $src->{ref};
  }
  elsif ( exists $src->{url} ) { %b = ( kind => 'url', address => $src->{url}, origin => $origin->('url') ) }
  elsif ($local)               { %b = ( kind => 'local', address => $local->{path}, origin => $origin->('local') ) }
  else                         { croak 'source '.$src->{name}.' has no "git", "url" or "local"'."\n" }
  $b{path} = [ @{ $src->{path} } ] if $src->{path};
  return \%b;
}

sub _local_dir {
  my ( $self, $local ) = @_;
  my $p = $local eq '~' ? path( $self->home )
    : $local =~ m{\A~[/\\]} ? path( $self->home )->child( substr $local, 2 )
    : path($local);
  $p = $p->absolute;
  if ( -d $p ) {
    my $real = eval { $p->realpath };
    return { path => "$real", exists => 1 } if defined $real;
  }
  return { path => "$p", exists => 0 };
}

=method is_trusted

    $r->is_trusted( shared => $backend );

True for a backend of C<user> origin; one of C<project> origin needs its
entry in skilletor's F<trust.json> with the same C<kind> and C<address>
(an entry that is a bare address, from before skilletor recorded the
kind, trusts the same address unless it is C<local>).

=cut

sub is_trusted {
  my ( $self, $name, $backend ) = @_;
  return 1 if $backend->{origin} eq 'user';
  my $entry = $self->_trust->{$name};
  return 0 unless defined $entry;
  return ( $backend->{kind} ne 'local' && $entry eq $backend->{address} ) ? 1 : 0 unless ref $entry;
  return 0 unless ref $entry eq 'HASH';
  return ( ( $entry->{kind} // '' ) eq $backend->{kind} && ( $entry->{address} // '' ) eq $backend->{address} ) ? 1 : 0;
}

has _trust => ( is => 'ro', isa => 'HashRef', init_arg => undef, lazy_build => 1 );

sub _build__trust {
  my ( $self ) = @_;
  my $file = path( $self->claude_dir )->child( 'skilletor', 'trust.json' );
  my $data = -f $file ? eval { JSON::MaybeXS->new( utf8 => 1 )->decode( $file->slurp_raw ) } : undef;
  return ref $data eq 'HASH' ? $data : {};
}

=method checkout

    my $dir = $r->checkout($backend);

The directory a backend is read from, or C<undef> when there is none: a
C<local> directory that exists; for C<git> and C<url> the cache directory
the skilletor command fills -- the first 16 hex digits of the sha256 of
the identity (a C<git> source's URL, or C<["URL","REF"]> with a C<ref>; a
C<url> source's URL) -- when it holds a checkout (C<.git> for C<git>).

=cut

sub checkout {
  my ( $self, $backend ) = @_;
  if ( $backend->{kind} eq 'local' ) {
    return -d $backend->{address} ? $backend->{address} : undef;
  }
  my $dir = path( $self->claude_dir )->child( 'skilletor', 'cache', $self->cache_name($backend) );
  return if -l $dir || !-d $dir;
  return if $backend->{kind} eq 'git' && !-e $dir->child('.git');
  return $dir->stringify;
}

=method cache_name

    $r->cache_name( { kind => 'git', address => $url, ref => 'main' } );   # 16 hex digits

=cut

sub cache_name {
  my ( $self, $backend ) = @_;
  my $identity = ( $backend->{kind} eq 'git' && defined $backend->{ref} && length $backend->{ref} )
    ? JSON::MaybeXS->new( utf8 => 0, canonical => 1 )->encode( [ $backend->{address}, $backend->{ref} ] )
    : $backend->{address};
  return substr( sha256_hex( Encode::encode( 'UTF-8', $identity ) ), 0, 16 );
}

sub _one_line {
  my ( $self, $error ) = @_;
  my ( $text ) = split /\n/, "$error";
  $text //= '';
  $text =~ s/ at \S+ line \d+\.?\z//;
  return $text;
}

__PACKAGE__->meta->make_immutable;

1;

=seealso

=over

=item * L<Langertha::Raider::SkillResolver>

=item * L<Langertha::Raider::SkillResolver::Sources::Config>

=item * L<Langertha::Raider::SkillResolver::Sources::Tree>

=back

=cut
