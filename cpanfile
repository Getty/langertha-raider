requires 'perl', '5.036';
requires 'Data::MessagePack';
requires 'Digest::SHA';
requires 'File::ShareDir';
requires 'File::Which';
requires 'Future';
requires 'Future::AsyncAwait', '0.66';
requires 'Getopt::Long';
requires 'HTML::TreeBuilder';
requires 'HTTP::Request::Common';
requires 'IO::Async';
requires 'IO::Async::SSL';
requires 'IO::Prompt::Tiny';
requires 'IPC::Run';
requires 'JSON::MaybeXS', '1.004000';   # first release with JSON::MaybeXS::true / false
requires 'Langertha', '0.504';
requires 'Log::Any';
requires 'MCP::Server';
requires 'Module::Runtime';
requires 'Moose';
requires 'namespace::autoclean', '0.31';
requires 'Net::Async::HTTP';
requires 'Net::Async::MCP', '0.008';
requires 'Net::Async::WebSearch', '0.004';
requires 'Path::Tiny';
requires 'Schedule::Cron';
requires 'Term::ANSIColor';
requires 'Time::HiRes';
requires 'URI';
requires 'YAML::PP';
recommends 'Term::ReadLine::Gnu';
recommends 'Skilletor';                 # skills read from skilletor sources; needs a release with its Perl library

on test => sub {
  requires 'Module::Pluggable';
  requires 'Test2::Suite';
};
