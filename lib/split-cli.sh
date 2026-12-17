# 先以当前用户身份更新名单，再调用特权助手。
source "$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)/app/helper.sh"

if (( EUID == 0 )); then
  fail "请从普通用户账号运行 NetFork，脚本会按需申请管理员权限。"
fi
readonly CLI_USER="$(id -un)"
is_root_only "$SYSTEM_HELPER" || fail "请先运行 ./enable-passwordless.sh 安装特权助手"

cli_status() {
  local snapshot
  snapshot="$("$SYSTEM_HELPER" status "$CLI_USER")" || return 1
  [ "$(state_value version "$snapshot")" = 2 ] || fail "请更新 NetFork 特权助手"
  printf '%s\n' "$snapshot"
}

cli_action() {
  /usr/bin/sudo -- "$SYSTEM_HELPER" "$1" "$CLI_USER" "${@:2}"
}

append_usb_routes() {
  (( $# > 0 )) || return 0
  local target
  for target in "$@"; do
    if ! { is_ipv4 "$target" && route_range_allowed "$target" 32; } &&
       ! is_cidr "$target" && ! is_domain "${target%.}"; then
      fail "无效或受保护的路由目标: $target"
    fi
  done
  local directory="$HOME/Library/Application Support/NetFork"
  mkdir -p "$directory"
  /usr/bin/perl - "$directory" "$@" <<'PERL'
use strict;
use warnings;
use File::Temp qw(tempfile);
use Fcntl qw(O_RDONLY O_NONBLOCK O_NOFOLLOW :flock);
use Errno qw(ENOENT);
my ($dir, @targets) = @ARGV;
my $path = "$dir/usb-routes.txt";
open my $lock, '>>', "$dir/.usb-routes.lock" or die "Cannot open list lock: $!\n";
flock($lock, LOCK_EX) or die "Cannot lock USB routes: $!\n";
my $data = '';
for my $source ($path, "$dir/extra-ips.txt") {
    if (sysopen(my $input, $source, O_RDONLY | O_NONBLOCK | O_NOFOLLOW)) {
        die "Invalid routes file: $source\n" unless -f $input && -s $input <= 65536;
        local $/;
        $data = <$input> // '';
        last;
    }
    die "Cannot read $source: $!\n" unless $! == ENOENT;
}
$data .= "\n" if length($data) && $data !~ /\n\z/;
$data .= join("\n", @targets) . "\n";
die "USB routes file exceeds 64 KiB\n" if length($data) > 65536;
my ($output, $temp) = tempfile('.usb-routes.XXXXXXXX', DIR => $dir, UNLINK => 1);
print {$output} $data or die "Cannot write USB routes: $!\n";
close $output or die "Cannot close USB routes: $!\n";
rename($temp, $path) or die "Cannot replace USB routes: $!\n";
PERL
}
