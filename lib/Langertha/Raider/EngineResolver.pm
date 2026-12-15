package Langertha::Raider::EngineResolver;
# ABSTRACT: Internal choice of engine, model and API key for a raider
our $VERSION = '0.505';
use Moose;
use namespace::autoclean;
use Carp qw( croak );
use Module::Runtime ();
use Langertha::Config ();

=head1 SYNOPSIS

    # Internal to Langertha-Raider -- no API promise.
    my $resolver = Langertha::Raider::EngineResolver->new(
      config         => $config,                 # Langertha::Raider::Config
      engine_options => { temperature => 0.2 },  # the -o pairs
      engine         => 'openai',                # optional, -e
    );

    my $name  = $resolver->engine_name;          # 'openai'
    my $class = $resolver->engine_class;         # 'Langertha::Engine::OpenAI'
    my %args  = $resolver->engine_args(mcp_servers => \@clients);
    my $engine = $resolver->build_engine(mcp_servers => \@clients);

=head1 DESCRIPTION

B<Internal module.> Its interface may change without notice.

The provider choice of L<Langertha::Raider::Application>: which engine
(flag, C<-o engine=>, C<engine:> in F<.raider.yml>, the first C<*_API_KEY>
in the environment, C<anthropic>), which model and API key it is built
with, and the constructor arguments of the L<Langertha> engine class --
the F<.raider.yml> engine options, the C<-o> engine options on top, and
the model, key, reasoning effort and prompt caching. Builds nothing but the
engine itself.

With L</provider> (C<raider --provider>) the provider activation decides
engine, engine class, model and URL instead, and the API key comes only
from the command line -- see L</provider>.

=cut

=attr config

The L<Langertha::Raider::Config> of the workspace. Required.

=cut

has config => (
  is       => 'ro',
  isa      => 'Langertha::Raider::Config',
  required => 1,
);

=attr engine_options

HashRef of the C<-o KEY=VALUE> options, raider's own keys (see
L<Langertha::Raider::Config/is_app_key>) included; only C<engine> of
those is read here.

=cut

has engine_options => (
  is      => 'ro',
  isa     => 'HashRef',
  default => sub { {} },
);

=attr provider

The completed activation of C<raider --provider>
(L<Langertha::Raider::Provider::Activation/activate_f>), or none. With it:

=over

=item * L</engine_name>, L</engine_class> and L</model> are the
activation's; C<-o engine=>, C<engine:>, C<model:> in F<.raider.yml>, the
table defaults and the C<*_API_KEY> autodetection do not apply.

=item * L</engine_args> set C<url> to the endpoint's C<base_url>, whatever
F<.raider.yml> says.

=item * L</engine_args> set C<connect_address> to the activation's: the
address raider checked for the endpoint host. The engine connects there
instead of resolving the name again (Langertha ADR 0037), while C<Host>,
TLS SNI and the certificate check stay on the host name; neither C<-o> nor
F<.raider.yml> can change it. An activation without one croaks: an
unpinned engine is never built in provider mode. The engine is built with
its own HTTP clients (none is passed in), so no client is shared with
another engine.

=item * L</api_key> comes only from C<-k> or C<-o api_key=>: never from
F<.raider.yml> and never from the environment, and C<api_key> is always
passed to the engine (C<undef> without a key), so the engine class does
not read its C<LANGERTHA_*_API_KEY> either. A key configured for another
provider never reaches this one.

=item * L</build_engine> turns off redirects on the engine's synchronous
user agent, so its requests stay on the endpoint's origin. With the pin,
Langertha itself refuses a redirect to another host on every backend, and
it keeps the key on its origin; but it follows a redirect on the same host
to another port (still pinned, without the key), and raider's rule is the
endpoint's origin, not only its address (chat requests are POSTs, which
Langertha never redirects).

=back

=cut

has provider => (
  is        => 'ro',
  isa       => 'HashRef',
  predicate => 'has_provider',
);

=attr engine_name

Langertha engine class shortcut, passed as C<engine>. Defaults to
C<-o engine=>, then to C<engine:> in F<.raider.yml>, then to the first
C<*_API_KEY> environment variable found, then to C<'anthropic'>.

=cut

has engine_name => (
  is       => 'ro',
  isa      => 'Str',
  lazy     => 1,
  builder  => '_build_engine_name',
  init_arg => 'engine',
);

sub _build_engine_name {
  my ($self) = @_;
  return $self->provider->{engine_name} if $self->has_provider;
  my $opt = $self->engine_options->{engine};
  return $opt if defined $opt && length $opt;
  my $yml = $self->config->engine;
  return $yml if defined $yml;
  return 'anthropic' if $ENV{ANTHROPIC_API_KEY};
  return 'openai'    if $ENV{OPENAI_API_KEY};
  return 'deepseek'  if $ENV{DEEPSEEK_API_KEY};
  return 'groq'      if $ENV{GROQ_API_KEY};
  return 'mistral'   if $ENV{MISTRAL_API_KEY};
  return 'gemini'    if $ENV{GEMINI_API_KEY};
  return 'anthropic';
}

my %DEFAULT_MODEL = (
  anthropic => 'claude-haiku-4-5',
  openai    => 'gpt-4o-mini',
  deepseek  => 'deepseek-chat',
  groq      => 'llama-3.3-70b-versatile',
  mistral   => 'mistral-small-latest',
  gemini    => 'gemini-2.5-flash',
  cerebras  => 'llama3.1-8b',
);

my %ENV_VAR = (
  anthropic  => 'ANTHROPIC_API_KEY',
  openai     => 'OPENAI_API_KEY',
  deepseek   => 'DEEPSEEK_API_KEY',
  groq       => 'GROQ_API_KEY',
  mistral    => 'MISTRAL_API_KEY',
  gemini     => 'GEMINI_API_KEY',
  minimax    => 'MINIMAX_API_KEY',
  cerebras   => 'CEREBRAS_API_KEY',
  openrouter => 'OPENROUTER_API_KEY',
  ollama     => undef,
  mock       => undef,
  virtual    => undef,
);

my %ENGINE_CLASS = (
  anthropic  => 'Langertha::Engine::Anthropic',
  openai     => 'Langertha::Engine::OpenAI',
  deepseek   => 'Langertha::Engine::DeepSeek',
  groq       => 'Langertha::Engine::Groq',
  mistral    => 'Langertha::Engine::Mistral',
  gemini     => 'Langertha::Engine::Gemini',
  minimax    => 'Langertha::Engine::MiniMax',
  cerebras   => 'Langertha::Engine::Cerebras',
  openrouter => 'Langertha::Engine::OpenRouter',
  ollama     => 'Langertha::Engine::Ollama',
  # The rule-driven test engine: no network, no key (-e mock -o rules_file=...).
  mock       => 'Langertha::Engine::Virtual',
  virtual    => 'Langertha::Engine::Virtual',
);

my @ENGINE_NAMES = qw(
  anthropic openai deepseek groq mistral gemini minimax cerebras openrouter ollama mock virtual
);

=method engine_names

    my @names = $resolver->engine_names;   # ('anthropic', 'openai', ...)

Every engine name L</engine_class> knows, always in the same order. Also
callable on the class.

=cut

sub engine_names {
  my ($self) = @_;
  return @ENGINE_NAMES;
}

=method api_key_env_vars

    my @vars = $resolver->api_key_env_vars;   # ('ANTHROPIC_API_KEY', ...)

The API key environment variables of all L</engine_names>, in that
order; engines without one are left out. Also callable on the class.

=cut

sub api_key_env_vars {
  my ($self) = @_;
  return grep { defined } map { $self->env_var_for_engine($_) } $self->engine_names;
}

=method env_var_for_engine

    my $var = $resolver->env_var_for_engine('openai');   # 'OPENAI_API_KEY'

The environment variable holding the API key of an engine; C<undef> for
engines without one (C<ollama>) and unknown ones. Also callable on the
class.

=cut

sub env_var_for_engine {
  my ( $self, $engine ) = @_;
  return $ENV_VAR{$engine};
}

=method default_model_for_engine

    my $model = $resolver->default_model_for_engine('openai');   # 'gpt-4o-mini'

The model an engine uses without an explicit C<-m>: raider's cheap
default from the built-in table, or -- for an engine the table does not
list -- the engine class's own C<default_model>. C<undef> for an engine
that requires an explicit model (e.g. openrouter). For display only;
L</model> imposes only the table default, never the engine's own. Also
callable on the class.

=cut

sub default_model_for_engine {
  my ( $self, $engine ) = @_;
  return $DEFAULT_MODEL{$engine} if defined $DEFAULT_MODEL{$engine};
  my $class = $ENGINE_CLASS{$engine} or return undef;
  my $model = eval {
    Module::Runtime::require_module($class);
    $class->default_model;   # croaks on engines that demand an explicit model
  };
  return defined $model && length $model ? $model : undef;
}

=attr model

Model identifier the engine is built with. Defaults to C<model> in
L</engine_options>, then C<model:> in F<.raider.yml>, then the per-engine
cheap default from the built-in table. With no such default the value is
empty and L</engine_args> passes no C<model>, so the engine's own
C<default_model> applies. An explicit C<model> always wins.

=cut

has model => (
  is      => 'ro',
  isa     => 'Str',
  lazy    => 1,
  builder => '_build_model',
);

sub _build_model {
  my ($self) = @_;
  return $self->provider->{model} if $self->has_provider;
  return $self->engine_options->{model}
    // $self->engine_yml_options->{model}
    // $DEFAULT_MODEL{$self->engine_name}
    // '';
}

=method has_model

True when a non-empty model resolves. False when no C<-m>, C<-o model=>,
C<model:> or table default is set, so L</engine_args> leaves C<model> off
and the engine falls back to its own C<default_model>.

=cut

sub has_model {
  my ($self) = @_;
  return length($self->model) ? 1 : 0;
}

=attr api_key

API key for the engine. Defaults to C<api_key> in L</engine_options>, then
C<api_key:> in F<.raider.yml>, then the engine's environment variable
(L</env_var_for_engine>). An explicit C<api_key> always wins.

A key from the environment variable is not passed to the engine when
Langertha moves the engine's url (L</url_moved_by_langertha>): then
L</engine_args> carries no C<api_key> and the engine class reads its own
key, which Langertha does not send to a moved url unless it is the engine's
own C<LANGERTHA_ENGINE_E<lt>NAMEE<gt>_API_KEY>. An explicit key (the
constructor's C<api_key>, C<-k>, C<-o api_key=>, C<api_key:> in
F<.raider.yml>) is the caller's choice and is passed to whatever url the
engine has.

A url the project chose (L</project_chose_url>: C<url:> of the project's
F<.raider.yml> or F<.raider/config.yml>, or the C<engine.base_url> of a
C<config_file:> it names) gets only a key the caller or the project itself
gave: C<-k>, C<-o api_key=>, or C<api_key:> of the project file. A key from
the environment or from C<api_key:> of the home file never goes there:
L</engine_args> then pass C<api_key> as C<undef>, so the engine class reads
none from the environment either (k237). C<url:> of the home file and
C<-o url=> are the person's own.

=cut

has api_key => (
  is      => 'ro',
  isa     => 'Str',
  lazy    => 1,
  builder => '_build_api_key',
);

# Set in BUILDARGS: api_key came from the constructor (-k), not the builder.
has _api_key_given => (
  is      => 'ro',
  isa     => 'Bool',
  default => 0,
);

sub _build_api_key {
  my ($self) = @_;
  return $self->engine_options->{api_key} // '' if $self->has_provider;
  my $configured = $self->_configured_api_key;
  return $configured if defined $configured;
  my $var = $self->env_var_for_engine($self->engine_name);
  return '' unless $var;
  return $ENV{$var} // '';
}

sub _configured_api_key {
  my ($self) = @_;
  return $self->engine_options->{api_key} // $self->engine_yml_options->{api_key};
}

# The key is the environment's, not the caller's: neither the constructor,
# -o api_key= nor .raider.yml set one.
sub _api_key_from_env {
  my ($self) = @_;
  return 0 if $self->has_provider || $self->_api_key_given;
  return defined $self->_configured_api_key ? 0 : 1;
}

=method langertha_config_class

The class raider asks where Langertha takes an engine's url from:
L<Langertha::Config>.

=cut

sub langertha_config_class { 'Langertha::Config' }

=method url_moved_by_langertha

    my $moved = $resolver->url_moved_by_langertha(\%engine_args);

True when the engine is built without a C<url> in C<%engine_args> and
Langertha sets one itself: from C<LANGERTHA_ENGINE_E<lt>NAMEE<gt>_URL>, or
from C<engine.base_url> in the engine's configuration file (the hand-written
or generated one, C<LANGERTHA_ENGINE_E<lt>NAMEE<gt>_CONFIG>, or the
C<config_file> in C<%engine_args>) -- the same order the engine's
constructor follows. A configuration file Langertha refuses counts as moved:
the engine croaks on it anyway, and no key goes out before that. A url set
there that equals the engine's built-in one counts as moved too (Langertha
has no public reader for that on the class).

=cut

sub url_moved_by_langertha {
  my ( $self, $args ) = @_;
  return 0 if $args && exists $args->{url};
  my $config = $self->langertha_config_class;
  my $class  = $self->engine_class;
  my $url    = $ENV{ $config->env_var( $class, 'URL' ) };
  return 1 if defined $url && length $url;
  my $base_url;
  eval {
    $base_url = $config->instance->engine_config( $class,
      config_file => $args ? $args->{config_file} : undef )->engine_settings->{base_url};
    1;
  } or return 1;
  return defined $base_url ? 1 : 0;
}

=method project_chose_url

    my $untrusted = $resolver->project_chose_url(\%engine_args, \%own);

True when the url the engine talks to was chosen by the project
(L<Langertha::Raider::Config/project_sets>), not by the person: the C<url>
in C<%engine_args> is the project file's, or there is none and Langertha
takes it from C<engine.base_url> of the C<config_file> the project file
names (the environment's C<LANGERTHA_ENGINE_E<lt>NAMEE<gt>_URL> is the
person's and wins over the file). C<%own> holds the keys the caller set
(C<-o>, the arguments of L</engine_args>), which are never the project's.
False with L</provider>. Such a url gets no key from the environment or the
home file (k237, see L</api_key>).

=cut

sub project_chose_url {
  my ( $self, $args, $own ) = @_;
  return 0 if $self->has_provider;
  return $self->_from_project( url => $own ) if exists $args->{url};
  return 0 unless $self->_from_project( config_file => $own );
  my $env = $ENV{ $self->langertha_config_class->env_var( $self->engine_class, 'URL' ) };
  return 0 if defined $env && length $env;
  return $self->url_moved_by_langertha($args);
}

# The engine option $key is the project file's: the caller did not set it
# (-o, the arguments of engine_args) and the project file does.
sub _from_project {
  my ( $self, $key, $own ) = @_;
  return 0 if $own && exists $own->{$key};
  return $self->config->project_sets( $self->engine_name, $key );
}

# The key may go to a url the project chose: it was given to the
# constructor (-k), by -o api_key=, or by the project file itself.
sub _api_key_for_project_url {
  my ($self) = @_;
  return 1 if $self->_api_key_given || defined $self->engine_options->{api_key};
  return $self->_from_project('api_key');
}

=method effort_levels

    my @levels = $resolver->effort_levels;   # ('none', 'minimal', 'low', ...)

The reasoning effort levels raider accepts: those of
L<Langertha::Role::ReasoningEffort/reasoning_effort> (C<none>, C<minimal>,
C<low>, C<medium>, C<high>, C<xhigh>, C<max>) and C<auto>, which sets none
and leaves the model at its own default. Also callable on the class.

=method is_effort_level

    $resolver->is_effort_level('high');   # 1

Whether a value is one of L</effort_levels>. Also callable on the class.

=cut

my @EFFORT_LEVELS = qw( none minimal low medium high xhigh max auto );

sub effort_levels {
  my ($self) = @_;
  return @EFFORT_LEVELS;
}

sub is_effort_level {
  my ( $self, $level ) = @_;
  return 0 unless defined $level && !ref $level;
  return scalar grep { $_ eq $level } $self->effort_levels;
}

=method checked_effort

    my $effort = $resolver->checked_effort('high', '--effort');   # 'high'
    my $none   = $resolver->checked_effort('auto', '--effort');   # ''

A level of L</effort_levels> as the engine gets it: itself, or empty for
C<auto> and for an empty value. Dies with C<Unknown reasoning effort> and
C<$where> for anything else. Also callable on the class.

=cut

sub checked_effort {
  my ( $self, $level, $where ) = @_;
  return '' unless defined $level && ( ref $level || length $level );
  die "Unknown reasoning effort '".( ref $level ? 'a '.lc( ref $level ) : $level )."' in ".$where   # die: the message is shown as is
    .' (one of '.join( ', ', $self->effort_levels ).")\n"
    unless $self->is_effort_level($level);
  return $level eq 'auto' ? '' : $level;
}

=attr reasoning_effort

The reasoning effort the engine is built with: one of L</effort_levels>
without C<auto>, or empty for none (the model's own default). Defaults to
C<reasoning_effort> in L</engine_options>, then C<reasoning_effort:> in
F<.raider.yml>; in each, C<effort> -- the name L<Langertha::Engine::Anthropic>
also takes -- is read when C<reasoning_effort> is not set. C<auto> at the
place that decides gives none. An explicit C<reasoning_effort> (C<--effort>)
always wins. A value that is no level dies, naming the place it came from.

=cut

has reasoning_effort => (
  is      => 'ro',
  isa     => 'Str',
  lazy    => 1,
  builder => '_build_reasoning_effort',
);

sub _build_reasoning_effort {
  my ($self) = @_;
  my $source = $self->reasoning_effort_source or return '';
  return $self->checked_effort( $source->{value}, $source->{where} );
}

around BUILDARGS => sub {
  my ( $orig, $class, @args ) = @_;
  my $args = $class->$orig(@args);
  $args->{_api_key_given} = 1 if defined $args->{api_key};
  $args->{reasoning_effort} = $class->checked_effort( $args->{reasoning_effort}, 'reasoning_effort' )
    if exists $args->{reasoning_effort};
  return $args;
};

=method reasoning_effort_source

    my $source = $resolver->reasoning_effort_source;
    # { value => 'high', where => '-o reasoning_effort', layer => 'cli', key => 'reasoning_effort' }
    # { value => 'low', where => 'the config file, effort', layer => 'config', key => 'effort' }

Where the default of L</reasoning_effort> comes from, unchecked: the first
of C<reasoning_effort> and C<effort> in L</engine_options> (C<layer>
C<cli>), then in F<.raider.yml> (C<layer> C<config>). Nothing when neither
sets one.

=cut

sub reasoning_effort_source {
  my ($self) = @_;
  for my $from ( [ cli => $self->engine_options, '-o ' ],
    [ config => $self->engine_yml_options, 'the config file, ' ] ) {
    my ( $layer, $opts, $where ) = @$from;
    for my $key (qw( reasoning_effort effort )) {
      next unless defined $opts->{$key};
      return { value => $opts->{$key}, where => $where.$key, layer => $layer, key => $key };
    }
  }
  return;
}

=method has_reasoning_effort

True when L</reasoning_effort> is a level; false when none is set.

=cut

sub has_reasoning_effort {
  my ($self) = @_;
  return length( $self->reasoning_effort ) ? 1 : 0;
}

=method prompt_cache_source

    my $source = $resolver->prompt_cache_source;
    # { value => 'off', where => '-o prompt_cache', layer => 'cli' }

Where an explicit C<prompt_cache> comes from, unparsed: L</engine_options>
(C<layer> C<cli>), then F<.raider.yml> (C<layer> C<config>). Nothing when
neither sets one.

=cut

sub prompt_cache_source {
  my ($self) = @_;
  for my $from ( [ cli => $self->engine_options, '-o ' ],
    [ config => $self->engine_yml_options, 'the config file, ' ] ) {
    my ( $layer, $opts, $where ) = @$from;
    next unless defined $opts->{prompt_cache};
    return { value => $opts->{prompt_cache}, where => $where.'prompt_cache', layer => $layer };
  }
  return;
}

=method prompt_cache_default

    $resolver->prompt_cache_default;   # 1 for engine 'anthropic'

Whether prompt caching is on when nothing configures it: only for
Anthropic's own API, that is when L</engine_class> is
L<Langertha::Engine::Anthropic> (or a subclass of it). The other engines
of the Anthropic wire (L<Langertha::Engine::AnthropicBase>: C<--provider>
endpoints of the C<anthropic> dialect, AKI, LM Studio, MiniMax, Moonshot)
are not known to accept the request field and stay off until
C<prompt_cache> is set. False for an engine class that does not load.

=cut

sub prompt_cache_default {
  my ($self) = @_;
  my $class = eval { $self->engine_class } or return 0;
  return 0 unless eval { Module::Runtime::require_module($class); 1 };
  return $class->isa('Langertha::Engine::Anthropic') ? 1 : 0;
}

=attr prompt_cache

Whether the engine is built with prompt caching
(L<Langertha::Role::PromptCache/prompt_cache>): C<prompt_cache> in
L</engine_options> (C<-o prompt_cache=off>), then C<prompt_cache:> in
F<.raider.yml>, each a boolean as L<Langertha::Raider::Config/parse_bool>
reads it (C<on>/C<off>, C<true>/C<false>, C<1>/C<0>, ...), then
L</prompt_cache_default>. A value that is no boolean croaks, naming the
place it came from. It matters on the Anthropic wire only: the engines of
the other wires cache on their own and are sent nothing.

=cut

has prompt_cache => (
  is       => 'ro',
  isa      => 'Bool',
  init_arg => undef,
  lazy     => 1,
  builder  => '_build_prompt_cache',
);

sub _build_prompt_cache {
  my ($self) = @_;
  my $source = $self->prompt_cache_source or return $self->prompt_cache_default;
  return $self->config->parse_bool( $source->{value}, 'prompt_cache in '.$source->{where} );
}

=attr prompt_cache_ttl

How long a cache entry lives
(L<Langertha::Role::PromptCache/prompt_cache_ttl>): C<5m> or C<1h>, from
C<prompt_cache_ttl> in L</engine_options>, then C<prompt_cache_ttl:> in
F<.raider.yml>; empty when neither sets one, and then none is sent and the
provider's own default applies (5 minutes). Anything else dies, naming the
place it came from.

=cut

has prompt_cache_ttl => (
  is       => 'ro',
  isa      => 'Str',
  init_arg => undef,
  lazy     => 1,
  builder  => '_build_prompt_cache_ttl',
);

sub _build_prompt_cache_ttl {
  my ($self) = @_;
  for my $from ( [ $self->engine_options, '-o ' ], [ $self->engine_yml_options, 'the config file, ' ] ) {
    my ( $opts, $where ) = @$from;
    my $ttl = $opts->{prompt_cache_ttl};
    next unless defined $ttl && ( ref $ttl || length $ttl );
    die "Unknown prompt_cache_ttl '".( ref $ttl ? 'a '.lc( ref $ttl ) : $ttl )."' in ".$where   # die: the message is shown as is
      ."prompt_cache_ttl (one of 5m, 1h)\n"
      unless !ref $ttl && $ttl =~ /\A(?:5m|1h)\z/;
    return $ttl;
  }
  return '';
}

=method api_key_env

Name of the environment variable of the current engine's API key, for
display; C<undef> for engines without one and with L</provider>.

=cut

sub api_key_env {
  my ($self) = @_;
  return undef if $self->has_provider;
  return $self->env_var_for_engine($self->engine_name);
}

=method engine_class

The L<Langertha> engine class of L</engine_name>. Dies with C<Unknown
engine: NAME> for a name it does not know.

=cut

sub engine_class {
  my ($self) = @_;
  return $self->provider->{engine_class} if $self->has_provider;
  my $class = $ENGINE_CLASS{$self->engine_name}
    or die "Unknown engine: ".$self->engine_name."\n";   # die: the message is shown as is
  return $class;
}

=method engine_yml_options

The engine options of F<.raider.yml> for L</engine_name>
(L<Langertha::Raider::Config/engine_options>).

=cut

sub engine_yml_options {
  my ($self) = @_;
  return $self->config->engine_options($self->engine_name);
}

=method cli_engine_options

The C<-o> pairs that go to the engine: L</engine_options> without
raider's own keys.

=cut

sub cli_engine_options {
  my ($self) = @_;
  my $opts = $self->engine_options;
  return { map { $_ => $opts->{$_} } grep { !$self->config->is_app_key($_) } keys %$opts };
}

=method engine_args

    my %args = $resolver->engine_args(mcp_servers => \@clients);

Engine constructor arguments: F<.raider.yml> then C<-o> (C<-o> wins),
raider's own keys left out, then C<%extra>. C<model> and C<api_key> go
last: L</model> and L</api_key> already resolve flag over C<-o> over
F<.raider.yml>, so an explicit C<-m> / C<-k> is never overwritten. A key
L</api_key> took from the environment is left out when
L</url_moved_by_langertha>: the engine class then reads its key itself.
For a url the project chose (L</project_chose_url>) C<api_key> is
C<undef> unless the key is the caller's or the project's own (see
L</api_key>). A C<langfuse_url> of the project file (not set by C<-o> or
C<%extra>) gets C<langfuse_enabled> C<0> -- Langertha would fill the
person's C<LANGFUSE_PUBLIC_KEY> and C<LANGFUSE_SECRET_KEY> from the
environment and send them and the prompts there -- unless both keys are
set by the project file itself or by the caller.
C<reasoning_effort> is L</reasoning_effort> -- or the one in C<%extra>,
where an empty or undefined value means none -- and never the unchecked
C<reasoning_effort> / C<effort> of the options. C<prompt_cache> is C<1>
when L</prompt_cache> is on, with L</prompt_cache_ttl> when one is set, and
neither is passed when it is off -- never the unparsed values of the
options.

=cut

sub engine_args {
  my ( $self, %extra ) = @_;
  my $effort = exists $extra{reasoning_effort}
    ? $self->checked_effort( delete $extra{reasoning_effort}, 'reasoning_effort' )
    : $self->reasoning_effort;
  my %own = ( %{$self->cli_engine_options}, %extra );
  my %args = (
    %{$self->engine_yml_options},
    %own,
  );
  delete @args{qw( model api_key reasoning_effort effort prompt_cache prompt_cache_ttl )};
  $args{reasoning_effort} = $effort if length $effort;
  if ($self->prompt_cache) {
    $args{prompt_cache}     = 1;
    $args{prompt_cache_ttl} = $self->prompt_cache_ttl if length $self->prompt_cache_ttl;
  }
  $args{api_key} = $self->api_key
    if length $self->api_key
    && !( $self->_api_key_from_env && $self->url_moved_by_langertha( \%args ) );
  # A url the project chose gets no key of the person's, and api_key is
  # passed as undef so the engine class reads none from the environment.
  $args{api_key} = $self->_api_key_for_project_url && length $self->api_key ? $self->api_key : undef
    if $self->project_chose_url( \%args, \%own );
  # A langfuse_url the project chose: core fills the person's Langfuse keys
  # from the environment, so Langfuse stays off unless both keys are the
  # project's own or the caller's.
  $args{langfuse_enabled} = 0
    if exists $args{langfuse_url} && $self->_from_project( langfuse_url => \%own )
    && grep { !( defined $args{$_} && length $args{$_} && ( exists $own{$_} || $self->_from_project( $_ => \%own ) ) ) }
      qw( langfuse_public_key langfuse_secret_key );
  $args{model}   = $self->model   if $self->has_model;
  if ($self->has_provider) {
    my $address = $self->provider->{connect_address};
    croak __PACKAGE__.': the provider activation carries no connect_address; not building an unpinned engine'
      unless defined $address && length $address;
    $args{url}             = $self->provider->{url};
    $args{connect_address} = $address;
    $args{api_key}         = length $self->api_key ? $self->api_key : undef;
  }
  return %args;
}

=method build_engine

    my $engine = $resolver->build_engine(mcp_servers => \@clients);
    my $other  = $resolver->build_engine(mcp_servers => \@clients, model => 'claude-haiku-5-5');

Loads L</engine_class> and builds it with L</engine_args>; with
L</provider> the engine connects to the checked address and its
synchronous user agent follows no redirect. A C<model> given here
replaces L</model> for this engine (a subagent's model, ADR 0020
E<sect>5), a C<reasoning_effort> L</reasoning_effort> (see
L</engine_args>). An engine that takes no reasoning effort for its model
(L</engine_takes_effort>) is built without one, so a level set for another
engine or model never fails a request. Prompt caching that is on only by
default (L</prompt_cache_default>) is likewise left out for an engine that
does not take it for its model (L</engine_takes_prompt_cache>); a
configured C<prompt_cache> is passed as it is.

=method engine_takes_effort

    $resolver->engine_takes_effort($engine);   # 1

Whether an engine takes a reasoning effort for the model it is built with:
its C<supports('reasoning_effort')>
(L<Langertha::Role::Capabilities/supports>). Also callable on the class.

=cut

sub engine_takes_effort {
  my ( $self, $engine ) = @_;
  return $engine->can('supports') && $engine->supports('reasoning_effort') ? 1 : 0;
}

=method engine_takes_prompt_cache

    $resolver->engine_takes_prompt_cache($engine);   # 1

Whether an engine takes the request field that switches prompt caching on,
for the model it is built with: its C<supports('prompt_cache')>. Also
callable on the class.

=cut

sub engine_takes_prompt_cache {
  my ( $self, $engine ) = @_;
  return $engine->can('supports') && $engine->supports('prompt_cache') ? 1 : 0;
}

sub build_engine {
  my ( $self, %extra ) = @_;
  my $model = delete $extra{model};
  my $class = $self->engine_class;
  Module::Runtime::require_module($class);
  my %args = ( $self->engine_args(%extra), defined $model ? ( model => $model ) : () );
  my $engine = $class->new(%args);
  # An engine that takes no reasoning effort for this model is built without
  # one: Langertha drops it there, but croaks for it on Gemini 2.5.
  my @drop = (
    ( defined $args{reasoning_effort} && !$self->engine_takes_effort($engine) ? 'reasoning_effort' : () ),
    # Prompt caching that nobody configured goes only where the wire takes it.
    ( $args{prompt_cache} && !$self->prompt_cache_source && !$self->engine_takes_prompt_cache($engine)
      ? qw( prompt_cache prompt_cache_ttl ) : () ),
  );
  if (@drop) {
    delete @args{@drop};
    $engine = $class->new(%args);
  }
  if ($self->has_provider && $engine->can('user_agent')) {
    # Not for the key (Langertha's agent strips it on another origin), and
    # no longer for another host (the pin refuses that hop, k141): for the
    # origin. The pin follows a hop on the same host to another port.
    $engine->user_agent->max_redirect(0);
    $engine->user_agent->requests_redirectable([]);
  }
  return $engine;
}

__PACKAGE__->meta->make_immutable;

1;

=seealso

=over

=item * L<Langertha::Raider::Application>

=item * L<Langertha::Raider::Config>

=back

=cut
