use strict;
use warnings;
use Test::More;
use Capture::Tiny qw(capture);
use Cwd           qw(abs_path);
use Encode        qw(encode);
use File::Temp    qw(tempdir);
use Path::Tiny    qw(path);
use Spreadsheet::JSSS;

my $script  = abs_path('script/jsss');
my $library = abs_path('lib');

sub jsss {
    my @args = @_;
    my ($out, $err, $exit) = capture {system($^X, "-I$library", $script, @args)};
    return ($exit >> 8, $out, $err);
}

subtest 'help and version' => sub {
    for my $help (['--help'], ['-h'], ['help']) {
        my ($status, $out, $err) = jsss(@$help);
        is($status, 0, "@$help exits 0");
        like($out, qr/jsss validate/, "@$help shows the synopsis");
        is($err, '', "@$help writes no error");
    }
    my ($status, $out, $err) = jsss('help', 'recalc');
    is($status, 0, 'help recalc exits 0');
    like($out, qr/jsss recalc/, 'help recalc shows the recalc command');
    like($out, qr{^Exit status:}mi, 'and the exit statuses');
    unlike($out, qr/jsss convert \[/, 'help recalc omits other commands');

    for my $case (['validate', '--help'], ['recalc', '-h'], ['convert', '--help'], ['docdir', '--help'], ['help', 'help']) {
        my $command = $case->[0] eq 'help' ? $case->[1] : $case->[0];
        ($status, $out, $err) = jsss(@$case);
        is($status, 0, "'@$case' exits 0");
        like($out, qr/^\s+jsss \Q$command\E(?: \[|$)/m, "'@$case' shows the $command command");
        unlike($out, qr/^SYNOPSIS/m, "'@$case' omits the overview");
        is($err, '', "'@$case' writes no error");
    }

    ($status, $out, $err) = jsss('--version');
    is($status, 0, '--version exits 0');
    is($out, "jsss $Spreadsheet::JSSS::VERSION\n", '--version prints the version');
};

subtest 'docdir prints the documentation directory' => sub {
    my ($status, $out, $err) = jsss('docdir');
    is($status, 0, 'docdir exits 0');
    is($out, abs_path('docs/jsss') . "\n", 'in a checkout it is docs/jsss');
    is($err, '', 'docdir writes no error');
    chomp $out;
    ok(-f "$out/specification.md", 'it holds the specification');
    ok(-f "$out/skills/jsss/SKILL.md", 'and the agent skill');
};

subtest 'usage errors exit 2' => sub {
    for my $case ([], ['--bogus'], ['frobnicate'], ['help', 'frobnicate'], ['help', 'validate', 'recalc']) {
        my ($status, $out, $err) = jsss(@$case);
        is($status, 2, "'@$case' exits 2");
        like($err, qr/^Usage:/m, "'@$case' prints the usage synopsis on stderr");
        is($out, '', "'@$case' writes nothing to stdout");
    }
    for my $case (['validate'], ['recalc'], ['convert', 'a.xlsx'],
        ['validate', 'a.jsss', 'sheet', 'extra'], ['recalc', '--force', 'a.jsss'], ['docdir', 'extra'])
    {
        my $command = $case->[0];
        my ($status, $out, $err) = jsss(@$case);
        is($status, 2, "'@$case' exits 2");
        like($err, qr/^jsss \Q$command\E: /m, "'@$case' names the command in the error");
        like($err, qr/^\s+jsss \Q$command\E(?: \[|$)/m, "'@$case' prints the $command synopsis on stderr");
        is($out, '', "'@$case' writes nothing to stdout");
    }
};

subtest 'non-ASCII paths and names' => sub {
    my $dir  = path(tempdir(CLEANUP => 1));
    my $book = $dir->child(encode('UTF-8', "n\x{F6}.jsss"));
    $book->mkpath;
    $book->child('index.json')->spew_raw(encode('UTF-8',
        qq({"format":"JSSS","version":"0.1","worksheets":[{"name":"Pr\x{FC}fung","file":"pr\x{FC}fung.jsonl"}]}\n)));
    $book->child(encode('UTF-8', "pr\x{FC}fung.jsonl"))->spew_raw(
        qq([{"heading":1,"name":"a","type":"integer"},{"name":"b","type":"integer","formula":"a*2"}]\n[1,0]\n));
    my ($status, $out, $err) = jsss('validate', "$book");
    is($out, encode('UTF-8', "pr\x{FC}fung.jsonl:2:B: error: stale value 0, expected 2\n"), 'listed file is not reported as unlisted');
    ($status, $out, $err) = jsss('validate', "$book", encode('UTF-8', "Pr\x{FC}fung"));
    is($out, encode('UTF-8', "pr\x{FC}fung.jsonl:2:B: error: stale value 0, expected 2\n"), 'worksheet name argument is found');
    ($status, $out, $err) = jsss('validate', $dir->child(encode('UTF-8', "\x{E4}.jsss"))->stringify);
    like($out, qr/\Q${\encode('UTF-8', "\x{E4}.jsss: error: workbook does not exist")}\E/, 'workbook path printed once encoded');
    is($status, 1, 'missing workbook exits 1');
    ($status, $out, $err) = jsss('recalc', $dir->child('missing.jsss')->stringify);
    is($status, 1, 'also for recalc');
    ($status, $out, $err) = jsss('validate', "l\xF6.jsss");
    is($status, 2, 'argument that is not UTF-8 exits 2');
    like($err, qr/^jsss: argument is not valid UTF-8/m, 'with a usage error');
    for my $case (["--\x{F6}\x{20AC}"], ['validate', "--\x{F6}\x{20AC}"]) {
        ($status, $out, $err) = jsss(map {encode('UTF-8', $_)} @$case);
        is($status, 2, 'unknown non-ASCII option exits 2');
        like($err, qr/^jsss(?: validate)?: Unknown option: \Q${\encode('UTF-8', "\x{F6}\x{20AC}")}\E$/m, 'and is printed as UTF-8');
        unlike($err, qr/Wide character/, 'without a warning');
    }
    ($status, $out, $err) = jsss('recalc', "$book");
    is($err, encode('UTF-8', "pr\x{FC}fung.jsonl: 1 row updated\n"), 'recalc writes the worksheet');
    like($book->child(encode('UTF-8', "pr\x{FC}fung.jsonl"))->slurp_raw, qr/^\[1,2\]$/m, 'with the new value');

    local $ENV{PERL_UNICODE} = 'SDA';
    $book->child(encode('UTF-8', "pr\x{FC}fung.jsonl"))->spew_raw(
        qq([{"heading":1,"name":"a","type":"integer"},{"name":"b","type":"integer","formula":"a*2"}]\n[1,0]\n));
    ($status, $out, $err) = jsss('validate', "$book", encode('UTF-8', "Pr\x{FC}fung"));
    is($out, encode('UTF-8', "pr\x{FC}fung.jsonl:2:B: error: stale value 0, expected 2\n"), 'PERL_UNICODE: same arguments and output');
    ($status, $out, $err) = jsss('recalc', "$book");
    is($err, encode('UTF-8', "pr\x{FC}fung.jsonl: 1 row updated\n"), 'PERL_UNICODE: same standard error');
};

subtest 'convert usage errors exit 2' => sub {
    for my $case (
        [['a.txt',  'a.jsss'], qr/unknown format of a\.txt/],
        [['a.jsss', 'a.ods'],  qr/cannot write OpenDocument/],
        [['a.xlsx', 'a.xls'],  qr/SOURCE or TARGET must be a JSSS workbook or archive/],
        )
    {
        my ($status, $out, $err) = jsss('convert', @{$case->[0]});
        is($status, 2, "convert @{$case->[0]} exits 2");
        like($err, $case->[1], 'with the reason');
        is($out, '', 'nothing on stdout');
    }
};

subtest 'convert with non-ASCII paths' => sub {
    my $dir    = path(tempdir(CLEANUP => 1));
    my $source = $dir->child(encode('UTF-8', "pr\x{FC}fung.jsss"));
    $source->mkpath;
    $source->child('index.json')->spew_raw(qq({"format":"JSSS","version":"0.1","worksheets":[{"name":"A","file":"a.jsonl"}]}\n));
    $source->child('a.jsonl')->spew_raw(qq(["x"]\n));
    local $ENV{PERL_UNICODE} = 'SDA';
    my $target = $dir->child(encode('UTF-8', "\x{E4}.jsss"));
    my ($status, $out, $err) = jsss('convert', "$source", "$target");
    is($status, 0, 'PERL_UNICODE: convert exits 0') or diag $err;
    is($target->child('a.jsonl')->slurp_raw, qq(["x"]\n), 'target written under the encoded name');
    ($status, $out, $err) = jsss('convert', "$source", "$target");
    like($err, qr/\Q${\encode('UTF-8', "\x{E4}.jsss exists")}\E/, 'existing target named once encoded');
};

subtest 'an interrupted convert cleans up' => sub {
    my $convert = sub {
        my ($dir, $patch) = @_;
        $dir->child('in.xls')->touch;
        my $code = "no warnings qw(redefine once); $patch; use Spreadsheet::JSSS::CLI;"
            . ' exit Spreadsheet::JSSS::CLI->run(argv => \@ARGV)';
        return capture {system($^X, "-I$library", '-e', $code, 'convert', '--force', $dir->child('in.xls'), $dir->child('out.jsss'))};
    };
    for my $case ([HUP => 129], [INT => 130], [TERM => 143]) {
        my ($signal, $status) = @$case;
        my $dir = path(tempdir(CLEANUP => 1));
        my (undef, undef, $exit) = $convert->($dir,
            "require Spreadsheet::JSSS::Format::XLS; *Spreadsheet::JSSS::Format::XLS::read_sheets = sub {kill $signal => \$\$; sleep 5}");
        is($exit, $status << 8, "SIG$signal exits $status");
        is_deeply([map {$_->basename} $dir->children], ['in.xls'], 'no scratch directory is left');
    }

    {
        local $SIG{HUP} = 'IGNORE';
        my $dir = path(tempdir(CLEANUP => 1));
        my ($out, undef, $exit) = $convert->($dir,
            'require Spreadsheet::JSSS::Format::XLS; *Spreadsheet::JSSS::Format::XLS::read_sheets = sub {kill HUP => $$; $_[0]->fail("went on")}');
        is($exit, 1 << 8, 'an ignored signal stays ignored, as under nohup');
        like($out, qr/went on/, 'and the conversion goes on');
    }

    # A signal between the two renames must not delete the old target with
    # the scratch directory.
    my $dir = path(tempdir(CLEANUP => 1));
    my $out = $dir->child('out.jsss');
    $out->mkpath;
    $out->child('index.json')->spew_raw("old\n");
    $convert->($dir,
        'BEGIN {*CORE::GLOBAL::rename = sub {my $ok = CORE::rename($_[0], $_[1]); kill TERM => $$; $ok}}'
        . ' use Spreadsheet::JSSS::Convert::Sheet; require Spreadsheet::JSSS::Format::XLS;'
        . ' *Spreadsheet::JSSS::Format::XLS::read_sheets = sub'
        . ' {[Spreadsheet::JSSS::Convert::Sheet->new(name => "S", file => "in.xls")]}');
    ok(-f $out->child('index.json'), 'a target is in place after a signal during the replacement');
    is_deeply([sort map {$_->basename} $dir->children], ['in.xls', 'out.jsss'], 'and no scratch directory');
};

done_testing;
