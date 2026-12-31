package UAD;
# 控制 Universal Audio Apollo 的混音器。走 UA Mixer Engine 在本機開的連接埠 4710，跟原廠控制台用的是同一條。
# 這不是原廠公開的介面，UAD 改版後可能要跟著改。
use strict; use warnings; use utf8;
use IO::Socket::INET; use IO::Select; use JSON::PP (); use Time::HiRes qw(time);
my $J = JSON::PP->new->utf8;

sub new {
    my $s = IO::Socket::INET->new(PeerAddr => '127.0.0.1', PeerPort => $ENV{UAD_PORT} || 4710, Timeout => 3) or die "UAD 混音器沒有開\n";
    my $self = bless { s => $s, buf => '' }, shift;
    for my $d (sort keys %{ $self->get('/devices')->{children} || {} }) { if ($self->val("/devices/$d", 'DeviceOnline')) { $self->{dev} = "/devices/$d"; last } }
    die "找不到 Apollo，請確認電源和連接線\n" unless $self->{dev};
    return $self;
}
sub get {
    my ($self, $path) = @_; syswrite $self->{s}, "get $path\0"; my $end = time + 4;
    while (time < $end) {
        while ($self->{buf} =~ s/\A([^\0]*)\0//) { my $j = eval { $J->decode($1) } or next; return $j->{data} || {} if ($j->{path} || '') eq $path }
        next unless IO::Select->new($self->{s})->can_read(0.5);
        sysread $self->{s}, my $x, 262144 or die "UAD 混音器斷線了\n"; $self->{buf} .= $x;
    }
    return {};
}
sub val { my ($self, $path, $key) = @_; my $p = $self->get($path)->{properties}{$key} or return; my $v = $p->{value}; return JSON::PP::is_bool($v) ? ($v ? 1 : 0) : $v }
# 設定後讀回來確認，沒有真的改到就說失敗
sub set {
    my ($self, $path, $key, $v) = @_; my $t = $v; utf8::encode($t); syswrite $self->{s}, "set $path/$key/value $t\0"; my $want = $v eq 'true' ? 1 : $v eq 'false' ? 0 : $v;
    for (1 .. 20) { select undef, undef, undef, 0.05; my $n = $self->val($path, $key); return 1 if defined $n && ($want =~ /^-?[\d.]+$/ && $n =~ /^-?[\d.e+-]+$/ ? abs($n - $want) < 0.06 : $n eq $want) }
    die "UAD 沒有接受設定：$key\n";
}
# 同一個設定一次改很多路：先全部送出，再逐一核對
sub set_all {
    my ($self, $key, $v, @p) = @_; syswrite $self->{s}, "set $_/$key/value $v\0" for @p; my $want = $v eq 'true' ? 1 : $v eq 'false' ? 0 : $v;
    for (1 .. 20) { select undef, undef, undef, 0.03; @p = grep { my $n = $self->val($_, $key); !defined $n || $n ne $want } @p; return 1 unless @p }
    die "UAD 沒有接受設定：$key\n";
}
sub list { my ($self, $what) = @_; return map { "$self->{dev}/$what/$_" } sort { $a <=> $b } keys %{ $self->get("$self->{dev}/$what")->{children} || {} } }
sub find { my ($self, $what, $name) = @_; for my $p ($self->list($what)) { return $p if ($self->val($p, 'Name') || '') eq $name } return }
sub send_path { my ($self, $ch, $id) = @_; for my $i (sort keys %{ $self->get("$ch/sends")->{children} }) { return "$ch/sends/$i" if $self->val("$ch/sends/$i", 'ID') eq $id } die "找不到送出 $id\n" }
# 放一個效果並套上旋鈕值（0 到 1）
sub load {
    my ($self, $slot, $name, @v) = @_; $self->set($slot, 'EffectName', $name); return unless @v;
    for (1 .. 40) { last if %{ $self->get("$slot/parameters")->{children} || {} }; select undef, undef, undef, 0.1 }
    for my $i (0 .. $#v) { syswrite $self->{s}, "set $slot/parameters/$i/NormalizedValue/value $v[$i]\0"; $self->val("$slot/parameters/$i", 'NormalizedValue') }
}
sub dump { my ($self, $slot) = @_; my $k = $self->get("$slot/parameters")->{children} || {}; return [ $self->val($slot, 'EffectName'), map { $self->val("$slot/parameters/$_", 'NormalizedValue') + 0 } sort { $a <=> $b } keys %$k ] }
# 把一個效果連同旋鈕、開關記下來，放到另一個插槽。放的時候先關著，全部放好才照原樣打開
sub snap { my ($self, $slot) = @_; my $k = $self->get("$slot/parameters")->{children} || {}; return { d => $self->dump($slot), power => $self->val($slot, 'Power'), text => [ map { $self->val("$slot/parameters/$_", 'StringValue') // '' } sort { $a <=> $b } keys %$k ] } }
sub put {
    my ($self, $slot, $s) = @_; $self->set($slot, 'EffectName', $s->{d}[0]); $self->set($slot, 'Power', 'false'); $self->load($slot, @{ $s->{d} }); return 1 unless $s->{text};
    for (1 .. 3) { my $n = $self->snap($slot)->{text}; my @bad = grep { ($n->[$_] // '') ne $s->{text}[$_] } 0 .. $#{ $s->{text} } or return 1; syswrite $self->{s}, "set $slot/parameters/$_/NormalizedValue/value $s->{d}[$_+1]\0" for @bad; select undef, undef, undef, 0.15 }
    return;
}
# ---- 混音設定：整份記下來，之後叫回來 ----
# 不記監聽、耳機、取樣率、時脈和 +24 dBu：叫回來時改到這些，螢幕閱讀器可能會突然沒聲音，或音量突然變大。
my %KEEP = (
    inputs  => [qw(Stereo IOType EnabledByUser Mute Solo SoloSafe FaderLevel Pan Pan2 RecordPreEffects OutputDestination OutputMonitorMixEnable TalkbackEnabled)],
    preamps => [qw(Gain Pad HiZ LowCut Phase 48V)], sends => [qw(Gain Bypass Pan PostFaderOverride)],
    auxs    => [qw(EnabledByUser Mute FaderLevel MixToMono SendPostFader)], cue => [qw(MixToMono MixInSource OutputDestination)],
    device  => [qw(HP1SendPostFader HP2SendPostFader HP3SendPostFader HP4SendPostFader DimAttenuation FuncSwitchMode)], root => [qw(PostFaderMetering ClipHold PeakHold Tempo)],
);
# 一次問很多條，再一起收
sub many {
    my ($self, @p) = @_; my %r;
    while (my @b = splice @p, 0, 40) {
        my %left = map { $_ => 1 } @b; syswrite $self->{s}, join '', map { "get $_\0" } @b; my $end = time + 8;
        while (%left && time < $end) {
            while ($self->{buf} =~ s/\A([^\0]*)\0//) { my $j = eval { $J->decode($1) } or next; my $k = $j->{path} // ''; $r{$k} = $j->{data} || {} if delete $left{$k} }
            last unless %left; next unless IO::Select->new($self->{s})->can_read(0.5); sysread $self->{s}, my $x, 262144 or die "UAD 混音器斷線了\n"; $self->{buf} .= $x;
        }
        die "UAD 混音器沒有回應\n" if %left;
    }
    return \%r;
}
sub kids { my ($n, $p) = @_; return map { "$p/$_" } sort { $a <=> $b } keys %{ $n->{children} || {} } }
sub state {
    my $self = shift; my $d = $self->{dev}; my (%v, %fx); my $r = $self->many('/', $d, map { "$d/$_" } qw(inputs auxs outputs));
    my $take = sub { my ($n, $p, $k) = @_; for (@{ $KEEP{$k} }) { my $x = $n->{properties}{$_} or next; $v{"$p|$_"} = $x->{value} if defined $x->{value} } };
    $take->($r->{'/'}, '', 'root'); $take->($r->{$d}, $d, 'device'); my $top = $self->many(map { kids($r->{"$d/$_"}, "$d/$_") } qw(inputs auxs outputs)); my @sub;
    for my $p (keys %$top) {
        my $n = $top->{$p}; my $q = $n->{properties}; my ($k) = $p =~ m{/(\w+)/\d+$};
        if ($k eq 'outputs') { $take->($n, $p, 'cue') if ($q->{IOType}{value} // '') eq 'Cue'; next }
        my $on = $q->{Active}{value}; next unless $on || $q->{Stereo}{value}; $take->($n, $p, $k) if $on; push @sub, map { "$p/$_" } grep { $n->{children}{$_} } $on ? qw(preamps sends effects) : 'preamps';      # 立體聲的右邊跟著左邊走，只有前級（含 48V）是自己的
    }
    my $s = $self->many(@sub); my $leaf = $self->many(map { kids($s->{$_}, $_) } @sub); my @par;
    for my $p (keys %$leaf) {
        my ($k) = $p =~ m{/(\w+)/\d+$}; if ($k ne 'effects') { $take->($leaf->{$p}, $p, $k); next }
        my $n = $leaf->{$p}{properties}{EffectName}{value} // ''; $fx{$p} = { name => $n, power => $leaf->{$p}{properties}{Power}{value} ? 1 : 0, d => [], text => [] }; push @par, "$p/parameters" if length $n;
    }
    my $l = $self->many(@par); my @k = map { kids($l->{$_}, $_) } @par; my $k = $self->many(@k);
    for (@k) { my ($f) = m{^(.*)/parameters/}; push @{ $fx{$f}{d} }, ($k->{$_}{properties}{NormalizedValue}{value} // 0) + 0; push @{ $fx{$f}{text} }, $k->{$_}{properties}{StringValue}{value} // '' }
    return { version => 1, device => $r->{$d}{properties}{DeviceTypeID}{value}, set => \%v, fx => \%fx };
}
sub plain { my $v = shift; return JSON::PP::is_bool($v) ? ($v ? 'true' : 'false') : $v }
sub same { my ($x, $y) = map { plain($_) } @_; return $x eq $y || $x =~ /^-?[\d.e+-]+$/ && $y =~ /^-?[\d.e+-]+$/ && abs($x - $y) < 0.01 }
sub fx_same { my ($x, $y) = @_; return $x->{name} eq $y->{name} && (!length $x->{name} || $x->{power} == $y->{power} && !grep { ($x->{text}[$_] // '') ne ($y->{text}[$_] // '') && abs(($x->{d}[$_] // 0) - ($y->{d}[$_] // 0)) > 0.0005 } 0 .. $#{ $x->{d} }) }
# 兩份哪裡不同
sub differ { my ($want, $now) = @_; return ([ grep { defined $now->{set}{$_} && !same($want->{set}{$_}, $now->{set}{$_}) } sort keys %{ $want->{set} } ], [ grep { !$now->{fx}{$_} || !fx_same($want->{fx}{$_}, $now->{fx}{$_}) } sort keys %{ $want->{fx} } ]) }
# 照記下的放回去。只改不同的地方。回傳 (沒有完全照原樣的, 需要但沒有打開的 48V)
sub restore {
    my ($self, $want, $phantom) = @_; my $write = sub { my ($k, $v) = @_; my ($p, $n) = split /\|/, $k; my $t = plain($v); utf8::encode($t); syswrite $self->{s}, "set $p/$n/value $t\0" };
    my $now = $self->state; my @link = grep { /\|Stereo$/ } @{ (differ($want, $now))[0] }; if (@link) { $write->($_, $want->{set}{$_}) for @link; select undef, undef, undef, 0.6; $now = $self->state }      # 先接好或拆開立體聲，通道才對得上
    my $on = sub { $_[0] =~ /\|48V$/ && $want->{set}{$_[0]} && !$phantom };
    for (1 .. 3) { my @d = grep { !$on->($_) } @{ (differ($want, $now))[0] } or last; $write->($_, $want->{set}{$_}) for sort { ($a =~ /\|48V$/ ? 1 : 0) <=> ($b =~ /\|48V$/ ? 1 : 0) || $a cmp $b } @d; select undef, undef, undef, 0.3; $now = $self->state }
    for my $f (@{ (differ($want, $now))[1] }) {
        my ($w, $n) = ($want->{fx}{$f}, $now->{fx}{$f}) ; next unless $n; if (!length $w->{name}) { eval { $self->set($f, 'EffectName', '') }; next }
        if ($w->{name} ne $n->{name}) { eval { $self->put($f, { d => [ $w->{name}, @{ $w->{d} } ], text => $w->{text} }) } }
        else { syswrite $self->{s}, "set $f/parameters/$_/NormalizedValue/value $w->{d}[$_]\0" for grep { abs($w->{d}[$_] - ($n->{d}[$_] // -1)) > 0.0005 } 0 .. $#{ $w->{d} } }
        eval { $self->set($f, 'Power', $w->{power} ? 'true' : 'false') };
    }
    select undef, undef, undef, 0.3; my ($a, $b) = differ($want, $self->state); my @v = map { m{^(.*)/preamps} ? $self->val($1, 'Name') : () } grep { $on->($_) } @$a;
    return ([ (grep { !$on->($_) } @$a), @$b ], \@v);
}
1;
