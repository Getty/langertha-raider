package Langertha::Raider::SkillResolver::Sources::Tree;
# ABSTRACT: Internal reader of one skill source tree: its skills and its bundles
our $VERSION = '0.505';
use Moose;
use namespace::autoclean;
use Carp qw( croak );
use JSON::MaybeXS ();
use Path::Tiny;
use YAML::PP ();

=head1 SYNOPSIS

    # Internal to Langertha-Raider -- no API promise.
    my $tree = Langertha::Raider::SkillResolver::Sources::Tree->new(
      dir    => '/home/me/.claude/skilletor/cache/79eb247685294166',
      source => 'shared',
    );
    my @names = $tree->names;                  # every skill the tree offers
    my $skill = $tree->skill('perl-moo');
    # { name, dir, file, template => 0|1, error? }  or undef
    my @entries = $tree->bundle_skills('perl'); # names and patterns, nested bundles included

=head1 DESCRIPTION

B<Internal module.> Its interface may change without notice.

One source of L<Langertha::Raider::SkillResolver::Sources> as a directory
on disk -- a C<local> directory or a checkout in the skilletor command's
cache -- read the way skilletor reads a source (taken over from the
retired Perl library, release 0.008000), for skills only:

=over

=item * B<Default layout.> C<skills/NAME/SKILL.md> (or C<SKILL.md.njk>),
then the skill paths a C<.claude-plugin/plugin.json> lists, then the
Claude project layout C<.claude/skills/NAME/> (best effort: a symlink or an
unreadable entry is skipped there, and so is a copy skilletor installed --
a directory whose F<.gitignore> is skilletor's own).

=item * B<With L</paths>> (a source's C<path>) the skills are those beneath
these directories and nothing else; a directory holding a skill file is
one skill, other directories are searched further (hidden ones only when
named).

=item * B<Safety.> Nothing leaves the tree: a path of C<path> or
C<plugin.json> is relative, has no C<..> and no symlink on the way, and a
symlink in C<skills/> fails the tree. A skill holding a symlink anywhere
is an error of that skill; so is a name found in two directories
(ignoring case).

=item * B<Templates.> A skill holding a C<.njk> file is a template; it is
reported as one, never rendered.

=back

Errors that fail the whole tree croak with the message (no trailing
location).

=attr dir

The source's root directory. Required.

=attr source

The source's name, for messages. Required.

=attr paths

The source's C<path> list, or C<undef> for the default layout.

=cut

has dir => (
  is       => 'ro',
  isa      => 'Str',
  required => 1,
);

has source => (
  is       => 'ro',
  isa      => 'Str',
  required => 1,
);

has paths => (
  is  => 'ro',
  isa => 'Maybe[ArrayRef[Str]]',
);

# The skill file skilletor puts its own .gitignore next to (an installed copy).
sub installed_gitignore { "# installed by skilletor, not committed (\"gitignore\": false in skilletor.json to commit)\n*\n" }

sub _fail {
  my ( $self, $message ) = @_;
  croak 'source '.$self->source.': '.$message."\n";
}

sub _root { path( $_[0]->dir ) }

=method names

Every skill name the tree offers, in the order found.

=cut

has _skills => (
  is         => 'ro',
  isa        => 'ArrayRef',
  init_arg   => undef,
  lazy_build => 1,
);

sub names { map { $_->{name} } @{ $_[0]->_skills } }

sub _build__skills {
  my ( $self ) = @_;
  return $self->_path_skills if defined $self->paths;
  my @found = $self->_layout_skills;
  push @found, $self->_plugin_skills( \@found );
  push @found, $self->_claude_skills( \@found );
  return \@found;
}

=method skill

    my $skill = $tree->skill('perl-moo');

The skill of exactly that name: C<< { name, dir, file, template } >> --
C<dir> and C<file> absolute, C<template> true when the skill holds a
C<.njk> file -- or C<< { name, error } >> when the skill cannot be served,
or C<undef> when the tree has no such skill.

=cut

sub skill {
  my ( $self, $name ) = @_;
  my ($item) = grep { $_->{name} eq $name } @{ $self->_skills } or return;
  return { name => $name, error => $item->{error} } if defined $item->{error};
  my $dir = $self->_root->child( $item->{rel} );
  my ( @files, @links );
  my $walk;
  $walk = sub {
    my ( $abs, $rel ) = @_;
    for my $child ( sort map { $_->basename } $abs->children ) {
      my $p = $abs->child($child);
      if    ( -l $p ) { push @links, $rel.'/'.$child }
      elsif ( -d $p ) { $walk->( $p, $rel.'/'.$child ) }
      else            { push @files, $rel.'/'.$child }
    }
  };
  my $ok = eval { $walk->( $dir, $item->{rel} ); 1 };
  undef $walk;
  return { name => $name, error => 'source '.$self->source.': cannot read '.$item->{rel} } unless $ok;
  return { name => $name, error => 'source '.$self->source.': symlink not allowed in source: '.$links[0] } if @links;
  return {
    name     => $name,
    dir      => $dir->stringify,
    file     => $self->_root->child( $item->{file} )->stringify,
    template => ( grep { /\.njk\z/ } @files ) ? 1 : 0,
  };
}

=method matching

    my @names = $tree->matching('perl-*');

The skill names of the tree a bundle or wildcard entry matches: a
pattern (C<*> is any run of characters but a line end) or an exact name.

=cut

sub matching {
  my ( $self, $entry ) = @_;
  return grep { $self->matches( $entry, $_ ) } $self->names;
}

=method matches

    $tree->matches( 'perl-*', 'perl-moo' );   # 1

=cut

sub matches {
  my ( $self, $pattern, $name ) = @_;
  my $re = join '[^\n\r\x{2028}\x{2029}]*', map { quotemeta } split /\*/, $pattern, -1;
  return $name =~ /\A$re\z/ ? 1 : 0;
}

=method bundle_skills

    my @entries = $tree->bundle_skills('getty-house');

The skill entries (names or patterns) of the bundle C<bundles/NAME.yaml>
(or C<.yml>) of the tree, with those of the bundles it includes, each
once. Entries that name another source (C<name@address>) are left out:
they are served by another source, which is not followed here. Croaks
when the bundle (or one it includes) is missing or cannot be read.

=cut

sub bundle_skills {
  my ( $self, $name ) = @_;
  my ( %seen_bundle, %seen, @out );
  my @todo = ( [ $name, undef ] );
  while ( my $next = shift @todo ) {
    my ( $bundle, $by ) = @$next;
    next if $seen_bundle{$bundle}++;
    my $def = $self->_bundle( $bundle, $by );
    for my $entry ( @{ $def->{skills} } ) {
      next if index( $entry, '@' ) >= 0 || $seen{$entry}++;
      push @out, $entry;
    }
    push @todo, map { [ $_, $bundle ] } @{ $def->{bundles} };
  }
  return @out;
}

sub _bundle {
  my ( $self, $name, $by ) = @_;
  my $where = 'bundle '.$name.( defined $by ? ' (included by '.$by.')' : '' );
  $self->_fail( $where.' not found' ) if defined $self->paths;
  my $bdir = $self->_root->child('bundles');
  $self->_fail( 'symlink not allowed in source: bundles' ) if -l $bdir;
  my @files = grep { -e $_ } map { $bdir->child( $name.$_ ) } qw( .yaml .yml );
  $self->_fail( $where.' not found' ) unless @files;
  $self->_fail( $where.': both bundles/'.$name.'.yaml and bundles/'.$name.'.yml exist' ) if @files > 1;
  my $file = $files[0];
  $self->_fail( 'symlink not allowed in source: bundles/'.$file->basename ) if -l $file;
  my $data = eval { YAML::PP->new->load_string( $file->slurp_utf8 ) };
  $self->_fail( 'bundles/'.$file->basename.': '.$self->_one_line($@) ) if $@;
  $self->_fail( 'bundles/'.$file->basename.': not a mapping' ) unless ref $data eq 'HASH';
  my %def;
  for my $key (qw( skills bundles )) {
    my $list = $data->{$key} // [];
    $self->_fail( 'bundles/'.$file->basename.': '.$key.' must be a list of strings' )
      unless ref $list eq 'ARRAY' && !grep { !defined $_ || ref $_ } @$list;
    $def{$key} = [ grep { length } map { s/\A\s+|\s+\z//gr } @$list ];
  }
  return \%def;
}

sub _one_line {
  my ( $self, $error ) = @_;
  my ( $text ) = split /\n/, "$error";
  $text //= '';
  $text =~ s/ at \S+ line \d+\.?\z//;
  return $text;
}

# SKILL.md or SKILL.md.njk in $dir (relative to the root: $rel), or undef. A symlinked one fails.
sub _skill_file {
  my ( $self, $dir, $rel ) = @_;
  for my $candidate ( 'SKILL.md', 'SKILL.md.njk' ) {
    my $p = $dir->child($candidate);
    next unless -e $p || -l $p;
    $self->_fail( 'symlink not allowed in source: '.$rel.'/'.$candidate ) if -l $p;
    return $rel.'/'.$candidate;
  }
  return;
}

sub _is_installed_copy {
  my ( $self, $dir ) = @_;
  my $gitignore = $dir->child('.gitignore');
  return 0 if -l $gitignore || !-f $gitignore;
  my $text = eval { $gitignore->slurp_utf8 };
  return ( defined $text && $text eq $self->installed_gitignore ) ? 1 : 0;
}

# The entries of a directory, sorted; a symlinked directory itself fails.
sub _entries {
  my ( $self, $dir, $rel ) = @_;
  $self->_fail( 'symlink not allowed in source: '.$rel ) if -l $dir;
  my @names = eval { sort map { $_->basename } $dir->children };
  $self->_fail( 'cannot read '.$rel ) if $@;
  return @names;
}

# One item per name ignoring case; a name in several directories is an error of each spelling.
sub _one_name {
  my ( $self, @items ) = @_;
  my ( %groups, @order );
  for my $item (@items) {
    my $key = lc $item->{name};
    push @order, $key unless $groups{$key};
    push @{ $groups{$key} }, $item;
  }
  return map {
    my $group = $groups{$_};
    @$group == 1 ? @$group : map {
      +{ name => $_->{name}, error => 'source '.$self->source.': skill '.$_->{name}.' found in '.scalar(@$group)
        .' directories: '.join( ', ', sort map { $_->{rel} } @$group ) }
    } @$group;
  } @order;
}

sub _layout_skills {
  my ( $self ) = @_;
  my $sdir = $self->_root->child('skills');
  return () unless -e $sdir || -l $sdir;
  my @found;
  for my $entry ( $self->_entries( $sdir, 'skills' ) ) {
    my $p = $sdir->child($entry);
    $self->_fail( 'symlink not allowed in source: skills/'.$entry ) if -l $p;
    next unless -d $p;
    my $file = $self->_skill_file( $p, 'skills/'.$entry ) // next;
    push @found, { name => $entry, rel => 'skills/'.$entry, file => $file };
  }
  return $self->_one_name(@found);
}

# The skills of the paths `.claude-plugin/plugin.json` lists that @$found does not hold.
sub _plugin_skills {
  my ( $self, $found ) = @_;
  my $pdir = $self->_root->child('.claude-plugin');
  my $p    = $pdir->child('plugin.json');
  return () unless -e $p;
  $self->_fail( 'symlink not allowed in source: .claude-plugin/plugin.json' ) if -l $pdir || -l $p;
  my $data = eval { JSON::MaybeXS->new( utf8 => 1 )->decode( $p->slurp_raw ) };
  $self->_fail( '.claude-plugin/plugin.json: invalid JSON ('.$self->_one_line($@).')' ) if $@;
  return () unless ref $data eq 'HASH' && exists $data->{skills};
  my $paths = ref $data->{skills} ? $data->{skills} : [ $data->{skills} ];
  $self->_fail( '.claude-plugin/plugin.json: "skills" must be a string or an array of strings' )
    unless ref $paths eq 'ARRAY' && !grep { !defined $_ || ref $_ } @$paths;
  my %dirs_of;
  push @{ $dirs_of{ lc $_->{name} } }, $_->{rel} for @$found;
  my @out;
  my $add = sub {
    my ( $rel, $file ) = @_;
    my $name = ( split m{/}, $rel )[-1];
    my @dirs = @{ $dirs_of{ lc $name } // [] };
    return if grep { $_ eq $rel } @dirs;
    $self->_fail( '.claude-plugin/plugin.json: skill "'.$name.'" found twice: '.$dirs[0].' and '.$rel ) if @dirs;
    push @{ $dirs_of{ lc $name } }, $rel;
    push @out, { name => $name, rel => $rel, file => $file };
  };
  for my $entry (@$paths) {
    my ( $dir, $rel ) = $self->_inner_dir( 'plugin.json skills path', $entry );
    if ( my $file = $self->_skill_file( $dir, $rel ) ) {
      $add->( $rel, $file );
      next;
    }
    for my $child ( $self->_entries( $dir, $rel ) ) {
      my $c = $dir->child($child);
      $self->_fail( 'symlink not allowed in source: '.$rel.'/'.$child ) if -l $c;
      next unless -d $c;
      my $file = $self->_skill_file( $c, $rel.'/'.$child ) // next;
      $add->( $rel.'/'.$child, $file );
    }
  }
  return @out;
}

# The Claude project layout `.claude/skills/`, best effort.
sub _claude_skills {
  my ( $self, $found ) = @_;
  my $base = $self->_root->child( '.claude', 'skills' );
  return () if -l $self->_root->child('.claude') || -l $base || !-d $base;
  my %known = map { ( lc $_->{name} => 1 ) } @$found;
  my @names = eval { sort map { $_->basename } $base->children } or return ();
  my @here;
  for my $entry (@names) {
    next if $known{ lc $entry };
    my $p = $base->child($entry);
    next if -l $p || !-d $p;
    my $file = eval { $self->_skill_file( $p, '.claude/skills/'.$entry ) } // next;
    next if $self->_is_installed_copy($p);
    push @here, { name => $entry, rel => '.claude/skills/'.$entry, file => $file };
  }
  return $self->_one_name(@here);
}

# The skills beneath the source's `path` values.
sub _path_skills {
  my ( $self ) = @_;
  my ( @found, %seen );
  my $visit;
  $visit = sub {
    my ( $dir, $rel, $named ) = @_;
    if ( my $file = $self->_skill_file( $dir, $rel ) ) {
      return if $self->_is_installed_copy($dir);
      push @found, { name => ( split m{/}, $rel )[-1], rel => $rel, file => $file } unless $seen{$rel}++;
      return;
    }
    return if !$named && ( split m{/}, $rel )[-1] =~ /\A\./;
    for my $entry ( $self->_entries( $dir, $rel ) ) {
      my $p = $dir->child($entry);
      $visit->( $p, $rel.'/'.$entry, 0 ) if !-l $p && -d $p;
    }
  };
  my $ok = eval {
    $visit->( $self->_inner_dir( '"path"', $_ ), 1 ) for @{ $self->paths };
    1;
  };
  my $error = $@;
  undef $visit;
  die $error unless $ok;
  return [ sort { $a->{name} cmp $b->{name} } $self->_one_name(@found) ];
}

# A relative path of the source as a directory inside it: (absolute Path::Tiny, relative).
# Neither `..`, an absolute path nor a symlink on the way leaves the root.
sub _inner_dir {
  my ( $self, $what, $entry ) = @_;
  $self->_fail( $what.' must not be absolute: '.$entry ) if $entry =~ m{\A(?:/|\\|[A-Za-z]:)};
  my @segments = grep { length && $_ ne '.' } split m{[/\\]}, $entry;
  $self->_fail( $what.' must not contain "..": '.$entry ) if grep { $_ eq '..' } @segments;
  $self->_fail( $what.' must not be the source root: '.$entry ) unless @segments;
  my $cur = $self->_root;
  for my $seg (@segments) {
    $cur = $cur->child($seg);
    $self->_fail( $what.' does not exist: '.$entry ) unless -e $cur || -l $cur;
    $self->_fail( 'symlink not allowed in source: '.$entry ) if -l $cur;
  }
  $self->_fail( $what.' is not a directory: '.$entry ) unless -d $cur;
  return ( $cur, join '/', @segments );
}

__PACKAGE__->meta->make_immutable;

1;

=seealso

=over

=item * L<Langertha::Raider::SkillResolver::Sources>

=item * L<Langertha::Raider::SkillResolver::Sources::Config>

=back

=cut
