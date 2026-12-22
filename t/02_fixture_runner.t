use strict;
use warnings;
use Test::More;
use Capture::Tiny qw(capture);
use File::Temp    qw(tempdir);
use Path::Tiny    qw(path);
use Spreadsheet::JSSS;

# The fixture runner must fail when an expectation differs; otherwise a
# broken runner would pass every fixture without checking anything.

sub run_runner {
    my ($root, %env) = @_;
    local @ENV{keys %env} = values %env;
    local $ENV{FIXIT};
    my ($out, $err, $exit) = capture {system($^X, '-Ilib', 't/03_fixtures.t', "$root")};
    return ($exit >> 8, $out . $err);
}

sub make_root {
    my (%files) = @_;
    my $root = path(tempdir(CLEANUP => 1));
    for my $name (keys %files) {
        my $file = $root->child($name);
        $file->parent->mkpath;
        $file->spew_raw($files{$name});
    }
    return $root;
}

my $version = "exit: 0\njsss $Spreadsheet::JSSS::VERSION\n";

my $good = make_root('01_cli/version.args' => "--version\n", '01_cli/version.expected' => $version);
my ($status, $output) = run_runner($good);
is($status, 0, 'matching expectation passes') or diag $output;

my $bad = make_root('01_cli/version.args' => "--version\n", '01_cli/version.expected' => "exit: 0\njsss 0\n");
($status, $output) = run_runner($bad);
isnt($status, 0, 'mismatching expectation fails');
like($output, qr/version\.expected/, 'failure names the expectation file');

($status, $output) = run_runner($good, TEST_FILTER => 'nope/');
isnt($status, 0, 'filter without a matching group fails');

my $index = qq({"format":"JSSS","version":"0.1","worksheets":[{"name":"S","file":"s.jsonl"}]}\n);
my $sheet = qq([{"heading":1,"name":"a","type":"integer"},{"name":"b","type":"integer","formula":"a*2"}]\n[1,0]\n[2,4]\n);
my %recalc = (
    '01_recalc/case.args'                 => "recalc\ncase.jsss\n",
    '01_recalc/case.jsss/index.json'      => $index,
    '01_recalc/case.jsss/s.jsonl'         => $sheet,
    '01_recalc/case.expected'             => "exit: 0\nstderr:\ns.jsonl: 1 row updated\n",
    '01_recalc/case.result/case.jsss/index.json' => $index,
);
my $recalc_good = make_root(%recalc,
    '01_recalc/case.result/case.jsss/s.jsonl' => $sheet =~ s/\[1,0\]/[1,2]/r);
($status, $output) = run_runner($recalc_good);
is($status, 0, 'matching recalc result passes') or diag $output;

my $recalc_bad = make_root(%recalc,
    '01_recalc/case.result/case.jsss/s.jsonl' => $sheet =~ s/\[1,0\]\n\[2,4\]/[2,4]\n[1,2]/r);
($status, $output) = run_runner($recalc_bad);
isnt($status, 0, 'recalc result with a reordered untouched line fails');
like($output, qr/s\.jsonl/, 'failure names the worksheet file');

my $empty = make_root('01_cli/readme.txt' => "no cases\n");
($status, $output) = run_runner($empty);
isnt($status, 0, 'group without cases fails');

done_testing;
