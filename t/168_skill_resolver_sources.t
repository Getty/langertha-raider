#!/usr/bin/env perl
# ABSTRACT: The skill sources resolver: skills skilletor.json declares, read from a local source or skilletor's cache without installing or fetching; reasons for what does not resolve (ADR 0020 section 6, k153, k192)
use strict;
use warnings;
use utf8;
use Test2::V0;
use lib 't/lib';
use Test::Raider::Env qw( isolate_home clear_engine_env );
isolate_home();
clear_engine_env();
BEGIN {
  eval { require Langertha::Engine::Virtual; 1 }
    or plan skip_all => 'needs Langertha::Engine::Virtual (Langertha 0.504 or later)';
}
use Digest::SHA qw( sha256_hex );
use Encode ();
use JSON::MaybeXS ();
use Path::Tiny;
use Langertha::Raider::Context;
use Langertha::Raider::CLI::Output;
use Langertha::Raider::SkillResolver::Sources;
use Test::Raider::MockAI qw( mock_app );

delete @ENV{qw( RAIDER_HALL_SOCKET RAIDER_PACK_DIRS )};

my @tmp;
sub tmp { push @tmp, Path::Tiny->tempdir; return $tmp[-1]->realpath }

my $json = JSON::MaybeXS->new( canonical => 1, utf8 => 1 );

# A home, a project and a local source with skills foo (plain) and tpl (a
# Nunjucks template); the project's skilletor.json declares the skills
# (default foo, tpl and nope@mine). The source is trusted unless untrusted => 1.
sub setup {
  my ( %o ) = @_;
  my $home = tmp();
  my $root = tmp();
  my $src  = tmp();
  $src->child('skills/foo/SKILL.md')->touchpath->spew_utf8("---\nname: foo\ndescription: Foo.\n---\n\nFOO-FROM-SOURCE\n");
  $src->child('skills/tpl/SKILL.md.njk')->touchpath->spew_utf8("---\nname: tpl\ndescription: T.\n---\n{{ x }}\n");
  $root->child('CLAUDE.md')->spew_utf8("Project.\n") unless $o{native};
  my $config = $o{config} // $json->encode( {
    sources => { mine => { local => "$src" } },
    install => { skills => $o{skills} // [qw( foo@mine tpl@mine nope@mine )], %{ $o{install} // {} } },
  } );
  $root->child('.claude/skilletor.json')->touchpath->spew_utf8($config);
  $home->child('.claude/skilletor/trust.json')->touchpath->spew_utf8(
    $json->encode( { mine => { kind => 'local', address => "$src" } } ) ) unless $o{untrusted};
  return ( $home, $root, $src );
}

sub resolver {
  my ( $home, $root ) = @_;
  return Langertha::Raider::SkillResolver::Sources->new( home => "$home", project_dir => "$root" );
}

sub cache_dir {
  my ( $home, $identity ) = @_;
  return $home->child( '.claude/skilletor/cache', substr( sha256_hex( Encode::encode( 'UTF-8', $identity ) ), 0, 16 ) );
}

subtest 'a declared skill: its SKILL.md in the source, nothing installed' => sub {
  my ( $home, $root, $src ) = setup();
  my $r = resolver( $home, $root );
  is( $r->resolve('foo'),
    { name => 'foo', dir => "$src/skills/foo", file => "$src/skills/foo/SKILL.md", via => 'skilletor:mine' },
    'name, dir and file point into the local source; via names it' );
  is( $r->resolve('FOO')->{dir}, "$src/skills/foo", 'the declaration matches ignoring case' );
  is( $r->why_unresolved('foo'), undef, 'no reason for a skill that resolves' );
  ok( !$root->child('.claude/skills')->exists, 'nothing installed into the project' );
  ok( !$home->child('.claude/skills')->exists, 'nor into the home' );
  ok( !$home->child('.claude/skilletor/cache')->exists, 'nothing written to the cache' );
};

subtest 'what does not resolve says why' => sub {
  my ( $home, $root ) = setup();
  my $r = resolver( $home, $root );
  is( $r->resolve('tpl'), undef, 'a template does not resolve' );
  like( $r->why_unresolved('tpl'), qr/\Askilletor: tpl\@mine is a template, which raider does not render/, '... because it is one' );
  is( $r->resolve('nope'), undef, 'a declared skill the source lacks' );
  is( $r->why_unresolved('nope'), 'skilletor: item not found in source mine: skill nope', '... says so' );
  is( $r->resolve('ghost'), undef, 'a name nobody declares' );
  is( $r->why_unresolved('ghost'), undef, '... has no reason' );
};

subtest 'an untrusted project source: unresolved, the trust request as reason' => sub {
  my ( $home, $root ) = setup( untrusted => 1 );
  my $r = resolver( $home, $root );
  is( $r->resolve('foo'), undef, 'does not resolve' );
  is( $r->why_unresolved('foo'), 'skilletor: source "mine" is not trusted -- run: skilletor trust mine', 'the reason' );
};

subtest 'a source of the user file is trusted as it is' => sub {
  my ( $home, $root, $src ) = setup( untrusted => 1, config => '{}' );
  $home->child('.claude/skilletor.json')->touchpath->spew_utf8( $json->encode( {
    sources => { mine => { local => "$src" } }, install => { skills => ['foo@mine'] } } ) );
  is( resolver( $home, $root )->resolve('foo')->{dir}, "$src/skills/foo", 'resolves without a trust entry' );
};

subtest 'a broken skilletor.json never dies; every name gets the error' => sub {
  my ( $home, $root ) = setup( config => '{ "sources": ' );
  my $r = resolver( $home, $root );
  is( dies { is( $r->resolve('foo'), undef, 'does not resolve' ) }, undef, 'no exception' );
  like( $r->why_unresolved('foo'), qr/\Askilletor: .*skilletor\.json: invalid JSON/, 'the config error, naming the file' );
  like( $r->why_unresolved('other'), qr/\Askilletor: /, 'for every name' );
  my ( $h2, $r2 ) = setup( skills => ['foo@elsewhere'] );
  like( resolver( $h2, $r2 )->why_unresolved('foo'), qr/references unknown source "elsewhere"/, 'an entry naming an unknown source' );
};

subtest 'git and url sources: read from the cache skilletor fills, never fetched' => sub {
  my $url = 'https://example.invalid/skills.git';
  my ( $home, $root ) = setup(
    config => $json->encode( {
      sources => { remote => { git => $url, ref => 'main' }, plain => { git => $url }, tar => { url => 'https://example.invalid/s.tar.gz' } },
      install => { skills => [qw( foo@remote bar@plain baz@tar )] },
    } ),
    untrusted => 1,
  );
  $home->child('.claude/skilletor/trust.json')->touchpath->spew_utf8( $json->encode( {
    remote => { kind => 'git', address => $url }, plain => $url, tar => { kind => 'url', address => 'https://example.invalid/s.tar.gz' } } ) );
  my $r = resolver( $home, $root );
  is( $r->resolve('foo'), undef, 'no cache: does not resolve' );
  is( $r->why_unresolved('foo'), 'skilletor: source "remote" is not in the cache -- run: skilletor sync', 'the reason' );
  ok( !$home->child('.claude/skilletor/cache')->exists, 'and nothing was fetched into it' );

  my $pinned = cache_dir( $home, '["'.$url.'","main"]' );
  $pinned->child('.git')->mkpath;
  $pinned->child('skills/foo/SKILL.md')->touchpath->spew_utf8("---\nname: foo\n---\nFOO\n");
  my $plain = cache_dir( $home, $url );
  $plain->child('.git')->mkpath;
  $plain->child('skills/bar/SKILL.md')->touchpath->spew_utf8("---\nname: bar\n---\nBAR\n");
  my $tar = cache_dir( $home, 'https://example.invalid/s.tar.gz' );
  $tar->child('skills/baz/SKILL.md')->touchpath->spew_utf8("---\nname: baz\n---\nBAZ\n");
  my $r2 = resolver( $home, $root );
  is( $r2->resolve('foo')->{dir}, "$pinned/skills/foo", 'a git source with a ref: the cache named by [url, ref]' );
  is( $r2->resolve('bar')->{dir}, "$plain/skills/bar", 'without a ref: by the url alone (a legacy trust entry)' );
  is( $r2->resolve('baz')->{dir}, "$tar/skills/baz", 'a url source: by its url' );
};

subtest 'wildcards and bundles of the declaring source' => sub {
  my ( $home, $root, $src ) = setup( skills => ['perl-*@mine'], install => { bundles => ['house@mine'] } );
  $src->child("skills/$_/SKILL.md")->touchpath->spew_utf8("---\nname: $_\n---\nX\n") for qw( perl-moo git-usage nested-one );
  $src->child('bundles/house.yaml')->touchpath->spew_utf8("description: House.\nskills:\n  - git-usage\n  - other\@https://example.invalid/x.git\nbundles:\n  - inner\n");
  $src->child('bundles/inner.yml')->touchpath->spew_utf8("description: Inner.\nskills:\n  - nested-*\n");
  my $r = resolver( $home, $root );
  is( $r->resolve('perl-moo')->{dir}, "$src/skills/perl-moo", 'a wildcard offers it' );
  is( $r->resolve('git-usage')->{dir}, "$src/skills/git-usage", 'a bundle offers it' );
  is( $r->resolve('nested-one')->{dir}, "$src/skills/nested-one", 'a bundle the bundle includes' );
  is( $r->resolve('other'), undef, 'an entry of another source is not followed' );
  is( $r->resolve('foo'), undef, 'a skill of the source nothing declares' );
};

subtest 'the Claude layout of a source, and a path' => sub {
  my ( $home, $root, $src ) = setup( skills => [qw( cl@mine inst@mine )] );
  $src->child('.claude/skills/cl/SKILL.md')->touchpath->spew_utf8("---\nname: cl\n---\nCL\n");
  $src->child('.claude/skills/inst/SKILL.md')->touchpath->spew_utf8("---\nname: inst\n---\nI\n");
  $src->child('.claude/skills/inst/.gitignore')->spew_utf8(
    "# installed by skilletor, not committed (\"gitignore\": false in skilletor.json to commit)\n*\n" );
  my $r = resolver( $home, $root );
  is( $r->resolve('cl')->{dir}, "$src/.claude/skills/cl", '.claude/skills of a source' );
  is( $r->resolve('inst'), undef, 'but not a copy skilletor installed there' );

  my ( $h2, $r2, $s2 ) = setup( config => '{}' );
  $s2->child('tools/deep/sk/SKILL.md')->touchpath->spew_utf8("---\nname: sk\n---\nSK\n");
  $r2->child('.claude/skilletor.json')->spew_utf8( $json->encode( {
    sources => { mine => { local => "$s2", path => 'tools' } }, install => { skills => [qw( sk@mine foo@mine )] } } ) );
  my $rp = resolver( $h2, $r2 );
  is( $rp->resolve('sk')->{dir}, "$s2/tools/deep/sk", 'with a path: the skills beneath it' );
  is( $rp->resolve('foo'), undef, 'and nothing else' );
};

subtest 'symlinks never lead out of a source' => sub {
  my ( $home, $root, $src ) = setup( skills => [qw( foo@mine )] );
  my $outside = tmp();
  $outside->child('secret')->spew_utf8('S');
  symlink( "$outside/secret", "$src/skills/foo/link" ) or skip_all 'no symlinks here';
  my $r = resolver( $home, $root );
  is( $r->resolve('foo'), undef, 'a skill holding a symlink does not resolve' );
  like( $r->why_unresolved('foo'), qr/\Askilletor: source mine: symlink not allowed in source: skills\/foo\/link\z/, 'the reason' );

  my ( $h2, $r2, $s2 ) = setup( skills => [qw( foo@mine )] );
  symlink( "$outside", "$s2/skills/evil" ) or skip_all 'no symlinks here';
  like( resolver( $h2, $r2 )->why_unresolved('foo'), qr/symlink not allowed in source: skills\/evil/, 'a symlink in skills/ fails the source' );
};

subtest 'without any skilletor.json nothing is read and nothing written' => sub {
  my $home = tmp();
  my $root = tmp();
  my $r = resolver( $home, $root );
  ok( !$r->has_config, 'no config' );
  is( $r->resolve('foo'), undef, 'nothing resolves' );
  is( $r->why_unresolved('foo'), undef, 'no reason' );
  ok( !$r->has_config_read, 'no config read' );
  ok( !$home->child('.claude')->exists, 'nothing under the home' );
};

subtest 'the context: catalogue first, sources after it, only in the Claude layout' => sub {
  my ( $home, $root, $src ) = setup();
  local $ENV{HOME} = "$home";
  my $c = Langertha::Raider::Context->new( root => "$root" );
  ok( $c->claude_layout, 'a Claude layout' );
  is( $c->skill_resolver->resolve('foo')->{dir}, "$src/skills/foo", 'not installed: from the source' );
  isa_ok( $c->skill_resolver->resolvers->[1], ['Langertha::Raider::SkillResolver::Sources'], 'resolver 2' );

  $root->child('.claude/skills/foo/SKILL.md')->touchpath->spew_utf8("---\ndescription: Installed.\n---\nINSTALLED\n");
  my $c2 = Langertha::Raider::Context->new( root => "$root" );
  is( $c2->skill_resolver->resolve('foo'),
    { name => 'foo', dir => "$root/.claude/skills/foo", file => "$root/.claude/skills/foo/SKILL.md" },
    'installed: the catalogue wins' );
  ok( !$c2->skill_resolver->resolvers->[1]->has_config_read, 'and the sources are not even read' );

  my ( $nhome, $nroot ) = setup( native => 1 );
  $nroot->child('.raider')->mkpath;
  $nroot->child('.raider/config.yml')->spew_utf8("engine: openai\n");
  local $ENV{HOME} = "$nhome";
  my $native = Langertha::Raider::Context->new( root => "$nroot" );
  ok( !$native->claude_layout, 'a raider project' );
  is( scalar @{ $native->skill_resolver->resolvers }, 1, 'the catalogue alone' );
  is( $native->skill_resolver->resolve('foo'), undef, 'skilletor.json is not read' );
};

# The person's CLAUDE_CONFIG_DIR is where the skilletor command keeps the user
# file, trust.json and the cache (k243): a git source of the user file there,
# its checkout in that dir's cache; a local source "~/..." of that file; and
# a home .claude/skilletor.json declaring other skills that must not be read.
sub ccd_setup {
  my $home = tmp();
  my $ccd  = tmp();
  my $root = tmp();
  $root->child('CLAUDE.md')->spew_utf8("Project.\n");
  my $url = 'https://example.invalid/ccd-skills.git';
  $home->child('tilde-src/skills/near/SKILL.md')->touchpath->spew_utf8("---\nname: near\n---\nNEAR\n");
  $ccd->child('skilletor.json')->spew_utf8( $json->encode( {
    sources => { remote => { git => $url }, tilde => { local => '~/tilde-src' } },
    install => { skills => [qw( foo@remote near@tilde )] },
  } ) );
  my $cache = $ccd->child( 'skilletor/cache', substr( sha256_hex( Encode::encode( 'UTF-8', $url ) ), 0, 16 ) );
  $cache->child('.git')->mkpath;
  $cache->child('skills/foo/SKILL.md')->touchpath->spew_utf8("---\nname: foo\n---\nFOO-FROM-CCD-CACHE\n");
  my $other = tmp();
  $other->child('skills/foo/SKILL.md')->touchpath->spew_utf8("---\nname: foo\n---\nFOO-FROM-HOME-FILE\n");
  $other->child('skills/bar/SKILL.md')->touchpath->spew_utf8("---\nname: bar\n---\nBAR\n");
  $home->child('.claude/skilletor.json')->touchpath->spew_utf8( $json->encode( {
    sources => { other => { local => "$other" } },
    install => { skills => [qw( foo@other bar@other )] },
  } ) );
  return ( $home, $ccd, $root, $cache );
}

subtest 'CLAUDE_CONFIG_DIR: the user file, trust and cache from there, through the context' => sub {
  my ( $home, $ccd, $root, $cache ) = ccd_setup();
  local $ENV{HOME} = "$home";
  local $ENV{CLAUDE_CONFIG_DIR} = "$ccd";
  my $c = Langertha::Raider::Context->new( root => "$root" );
  ok( $c->claude_layout, 'a Claude layout' );
  my $sources = $c->skill_resolver->resolvers->[1];
  is( $sources->claude_dir, "$ccd", 'the sources resolver looks in CLAUDE_CONFIG_DIR' );
  is( $c->skill_resolver->resolve('foo'),
    { name => 'foo', dir => "$cache/skills/foo", file => "$cache/skills/foo/SKILL.md", via => 'skilletor:remote' },
    'a skill of the user file there, read from the cache there' );
  is( ( $c->skill_resolver->resolve('near') // {} )->{dir}, "$home/tilde-src/skills/near",
    'a "~" of a local source is still the home, not the config dir' );
  is( $c->skill_resolver->resolve('bar'), undef, 'the home .claude/skilletor.json is not read' );
};

subtest 'CLAUDE_CONFIG_DIR: the home is no project, even when it is not the config dir parent' => sub {
  my ( $home, $ccd, undef, $cache ) = ccd_setup();
  my $r = Langertha::Raider::SkillResolver::Sources->new(
    home => "$home", claude_dir => "$ccd", project_dir => "$home" );
  is( $r->resolve('foo')->{dir}, "$cache/skills/foo", 'the user file of the config dir' );
  is( $r->resolve('bar'), undef, 'the home .claude/skilletor.json is not taken as a project file' );
};

subtest 'a CLAUDE_CONFIG_DIR from a project settings env does not move the user file' => sub {
  my ( $home, $ccd, $root ) = ccd_setup();
  local $ENV{HOME} = "$home";
  local $ENV{CLAUDE_CONFIG_DIR};
  delete $ENV{CLAUDE_CONFIG_DIR};
  # A trusted folder, so the project env is applied (k240).
  $home->child('.claude.json')->spew_utf8( $json->encode( { projects => { "$root" => { hasTrustDialogAccepted => JSON::MaybeXS->true } } } ) );
  $root->child('.claude/settings.json')->touchpath->spew_utf8( $json->encode( { env => { CLAUDE_CONFIG_DIR => "$ccd" } } ) );
  my $c = Langertha::Raider::Context->new( root => "$root" );
  is( [ $c->apply_env ], ['CLAUDE_CONFIG_DIR'], 'the project env is applied' );
  is( $ENV{CLAUDE_CONFIG_DIR}, "$ccd", 'and points elsewhere now' );
  is( $c->skill_resolver->resolvers->[1]->claude_dir, "$home/.claude", 'the resolver keeps the person\'s own dir' );
  my $foo = $c->skill_resolver->resolve('foo');
  is( $foo->{via}, 'skilletor:other', 'a skill resolves from the home file' );
  like( path( $foo->{file} )->slurp_utf8, qr/FOO-FROM-HOME-FILE/, 'not from the dir the project set' );
};

# A Claude project whose agent "briefed" declares @skills; the agent tool spawns it.
sub project {
  my ( @skills ) = @_;
  my ( $home, $root, $src ) = setup();
  $ENV{HOME} = "$home";
  $root->child('.claude/agents/briefed.md')->touchpath->spew_utf8(
    "---\nname: briefed\ndescription: Briefed.\nbriefing:\n  skills: [ ".join( ', ', @skills )." ]\n---\nBRIEFED-BODY\n" );
  my @events;
  my $app = mock_app(
    root     => "$root",
    on_event => sub { my ( $type, %p ) = @_; push @events, { type => $type, %p } },
    script   => [
      { tool_calls => [ [ agent => { description => 'd', prompt => 'THE-TASK', subagent_type => 'briefed' } ] ] },
      { text => 'child answer' },
      { text => 'parent answer' },
    ],
  );
  return ( $app, \@events, $root, $src );
}

sub user_text {
  my ( $req ) = @_;
  my ($m) = grep { $_->{role} eq 'user' } @{ $req->{body}{messages} };
  my $c = $m->{content};
  my $text = ref $c ? join( '', map { $_->{text} // '' } @$c ) : $c;
  $text =~ s/\A\[situation\][^\n]*\n\n//;
  return $text;
}

my $TPL_REASON = 'skilletor: tpl@mine is a template, which raider does not render (skilletor sync installs it rendered)';

subtest 'spawn: briefed with the skill read from its source' => sub {
  local $ENV{HOME} = $ENV{HOME};
  my ( $app, $events, $root, $src ) = project('foo');
  is( '' . $app->run('go'), 'parent answer', 'the caller answers' );
  like( user_text( $app->mock_engine->requests->[1] ),
    qr{<skill name="foo" dir="\Q$src\E/skills/foo">\nFOO-FROM-SOURCE\n</skill>\n\n---\n\n# Original task\n\nTHE-TASK\z},
    'the body and the source dir' );
};

subtest 'spawn: a template is refused with the reason; without a reason the plain note' => sub {
  local $ENV{HOME} = $ENV{HOME};
  my ( $app, $events ) = project(qw( foo tpl ghost ));
  is( '' . $app->run('go'), 'child answer', 'the caller goes on' );
  my $r = $app->mock_engine->results->[-1];
  ok( $r->{result}{isError}, 'the agent call fails' );
  is( $r->{result}{content}[0]{text},
    "briefing: agent 'briefed' references unknown skill(s): tpl ($TPL_REASON), ghost",
    'the reason per skill, none for the unknown one' );
  is( scalar @{ $app->mock_engine->requests }, 2, 'no child request' );
  is( [ grep { $_->{type} =~ /\Aagent\./ } @$events ], [], 'nothing started' );
};

subtest 'config explain: where each skill resolved, why the others did not' => sub {
  local $ENV{HOME} = $ENV{HOME};
  my ( $app, undef, $root ) = project(qw( foo tpl ghost ));
  my %agent = map { $_->{name} => $_ } @{ $app->explain_config->{agents} };
  is( $agent{briefed}{missing_skills}, [qw( tpl ghost )], 'missing_skills' );
  is( $agent{briefed}{missing_reasons}, { tpl => $TPL_REASON }, 'missing_reasons' );
  is( $agent{briefed}{skill_via}, { foo => 'skilletor:mine' }, 'skill_via' );

  my $buf = '';
  open my $fh, '>:encoding(UTF-8)', \$buf or die $!;
  Langertha::Raider::CLI::Output->new( out => $fh )->config_report( {
    file => '/x/.raider.yml', exists => 1, engine => 'openai', values => [], ignored => [],
    agents => [ $agent{briefed} ],
  } );
  close $fh;
  my $text = Encode::decode( 'UTF-8', $buf );
  like( $text, qr/skills foo \(skilletor:mine\), tpl, ghost$/m, 'the skill found in a source is marked' );
  like( $text, qr/^    unknown skills: tpl \(\Q$TPL_REASON\E\), ghost \(the agent tool refuses to start it\)$/m,
    'the unknown ones with their reasons' );
};

done_testing;
