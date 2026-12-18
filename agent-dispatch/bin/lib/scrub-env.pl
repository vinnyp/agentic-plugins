#!/usr/bin/env perl
use strict;
use warnings;
my @base = qw(GIT_AUTHOR_NAME GIT_AUTHOR_EMAIL GIT_COMMITTER_NAME GIT_COMMITTER_EMAIL GIT_CONFIG_GLOBAL GIT_CONFIG_NOSYSTEM HOME PATH USER LOGNAME SHELL TMPDIR LANG LC_ALL LC_COLLATE LC_CTYPE LC_MESSAGES LC_MONETARY LC_NUMERIC LC_TIME TERM TZ NO_COLOR CI SSH_AUTH_SOCK GPG_TTY GNUPGHOME XDG_CONFIG_HOME XDG_CACHE_HOME XDG_DATA_HOME XDG_STATE_HOME XDG_RUNTIME_DIR HOMEBREW_PREFIX HOMEBREW_CELLAR HOMEBREW_REPOSITORY GOPATH GOROOT GOBIN GOCACHE GOMODCACHE GOENV GOFLAGS GOTOOLCHAIN GOPROXY GOSUMDB GONOSUMDB GOPRIVATE GONOPROXY CGO_ENABLED CARGO_HOME RUSTUP_HOME JAVA_HOME PYENV_ROOT VIRTUAL_ENV NVM_DIR PNPM_HOME VOLTA_HOME DEVELOPER_DIR SDKROOT PERL5LIB GEM_HOME SSL_CERT_FILE SSL_CERT_DIR REQUESTS_CA_BUNDLE CURL_CA_BUNDLE NODE_EXTRA_CA_CERTS http_proxy https_proxy no_proxy HTTP_PROXY HTTPS_PROXY NO_PROXY);
my %runtime = (
 codex => [qw(OPENAI_API_KEY CODEX_API_KEY OPENAI_BASE_URL CODEX_HOME)],
 agy => [qw(GEMINI_API_KEY GOOGLE_API_KEY GOOGLE_APPLICATION_CREDENTIALS GOOGLE_CLOUD_PROJECT GOOGLE_CLOUD_LOCATION GOOGLE_GENAI_USE_VERTEXAI)],
 claude => [qw(ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN ANTHROPIC_BASE_URL ANTHROPIC_MODEL ANTHROPIC_SMALL_FAST_MODEL CLAUDE_CODE_OAUTH_TOKEN CLAUDE_CONFIG_DIR CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX ANTHROPIC_VERTEX_PROJECT_ID CLOUD_ML_REGION GOOGLE_APPLICATION_CREDENTIALS AWS_REGION AWS_PROFILE AWS_CONFIG_FILE AWS_SHARED_CREDENTIALS_FILE)],
);
sub usage { print STDERR "scrub-env: usage: [--runtime codex|agy|claude] [--keep NAME]... -- command [args] | --list\n"; exit 2; }
my %keep = map { $_ => 1 } @base;
my ($list, $separator) = (0, 0);
while (@ARGV) {
 my $arg = shift @ARGV;
 if ($arg eq '--') { $separator = 1; last; }
 if ($arg eq '--list') { $list = 1; next; }
 if ($arg eq '--runtime') {
  usage() unless @ARGV;
  my $r = shift @ARGV;
  usage() unless exists $runtime{$r};
  $keep{$_} = 1 for @{$runtime{$r}};
 } elsif ($arg eq '--keep') {
  usage() unless @ARGV;
  my $name = shift @ARGV;
  usage() unless $name =~ /^[A-Za-z_][A-Za-z0-9_]*$/;
  $keep{$name} = 1;
 } else { usage(); }
}
if ($list) { usage() if $separator || @ARGV; print "$_\n" for sort keys %keep; exit 0; }
usage() unless $separator && @ARGV;
for my $k (keys %ENV) { delete $ENV{$k} unless $keep{$k}; }
my @cmd = @ARGV;
no warnings 'exec'; # Emit exactly our one-line diagnostic on failure.
exec { $cmd[0] } @cmd or do {
 my $code = $!{ENOENT} ? 127 : 126;
 my $reason = "$!";
 $cmd[0] =~ s/[\r\n]/ /g;
 print STDERR "scrub-env: cannot run $cmd[0]: $reason\n";
 exit $code;
};
