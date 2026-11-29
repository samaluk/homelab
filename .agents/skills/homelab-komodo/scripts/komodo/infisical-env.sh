#!/usr/bin/env bash
set -euo pipefail
umask 077

stack="${KOMODO_STACK_NAME:-${PWD##*/}}"
domain="https://infisical.malukzedan.synology.me"
client_id="[[INFISICAL_CLIENT_ID]]"
client_secret="[[INFISICAL_SECRET]]"
project_id="[[INFISICAL_PROJECT_ID]]"

fail() {
  printf '%s\n' "$1" >&2
  exit 1
}

[[ "$stack" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]] || fail 'Invalid Infisical stack folder'
[[ ! -d .env ]] || fail 'Cannot replace a directory with .env'
perl -MJSON::PP -e 1 2>/dev/null || fail 'Infisical hook requires Perl with JSON::PP'

request() {
  curl -q --proto '=https' --silent --show-error --fail --connect-timeout 5 --max-time 30 "$@"
}

if ! token="$(
  printf '%s\0%s' "$client_id" "$client_secret" |
    perl -MJSON::PP -0777 -ne '
      my ($id, $secret) = split /\x00/, $_, 2;
      print encode_json({clientId => $id, clientSecret => $secret});
    ' |
    request --header 'Content-Type: application/json' --data-binary @- \
      "$domain/api/v1/auth/universal-auth/login" |
    perl -MJSON::PP -0777 -ne '
      my $token = decode_json($_)->{accessToken};
      die unless defined($token) && $token =~ /\A[A-Za-z0-9_.-]+\z/;
      print $token;
    ' 2>/dev/null
)"; then
  fail 'Infisical machine identity login failed'
fi
[[ -n "$token" ]] || fail 'Infisical machine identity returned no token'
unset client_id client_secret

read_folder() {
  printf 'Authorization: Bearer %s\n' "$token" |
    request --header @- --get "$domain/api/v4/secrets" \
      --data-urlencode "projectId=$project_id" \
      --data-urlencode 'environment=prod' \
      --data-urlencode "secretPath=$1" \
      --data-urlencode 'includeImports=true' \
      --data-urlencode 'expandSecretReferences=true'
}

tmp_env="$(mktemp .env.XXXXXXXX)"
trap 'rm -f -- "$tmp_env"' EXIT

if ! { read_folder / && printf '\0' && read_folder "/$stack"; } |
  perl -MJSON::PP -0777 -ne '
    my @folders = split /\x00/, $_, -1;
    die unless @folders == 2;
    my %env;
    for my $folder (@folders) {
      my $data = decode_json($folder);
      die unless ref($data->{secrets}) eq "ARRAY";
      my @imports = map { reverse @{$_->{secrets}} } @{$data->{imports} // []};
      for my $secret (@imports, @{$data->{secrets}}) {
        my ($key, $value) = @{$secret}{qw(secretKey secretValue)};
        die unless defined($key) && $key =~ /\A[A-Za-z_][A-Za-z0-9_]*\z/ &&
          defined($value) && !ref($value) && $value !~ /[\x00-\x07\x0b\x0e-\x1f]/ &&
          !$secret->{secretValueHidden};
        $env{$key} = $value;
      }
    }
    die unless %env;
    for my $key (sort keys %env) {
      my $value = $env{$key};
      $value =~ s/\$/\$\$/g;
      print $key, "=", encode_json("$value"), "\n";
    }
  ' > "$tmp_env" 2>/dev/null || [[ ! -s "$tmp_env" ]]; then
  fail "Infisical could not render .env for $stack"
fi

mv -f -- "$tmp_env" .env
printf '.env populated for %s\n' "$stack"
