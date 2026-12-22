use strict;
use warnings;
use Test::More;
use Test::Dirs 0.07;
use Capture::Tiny         qw(capture);
use Cwd                   qw(getcwd);
use File::Copy::Recursive qw(dircopy);
use File::Find            qw(find);
use Path::Tiny            qw(path);
use lib 't/lib';
use Spreadsheet::JSSS::CLI;
use Test::JSSS::Dump;

# Runs the cases under t/fixtures/ as described in docs/jsss/fixtures.md. An
# optional root argument lets t/02_fixture_runner.t test the runner itself.
my $root = path(shift(@ARGV) // 't/fixtures')->absolute;
my $pod  = path('script/jsss')->absolute->stringify;

sub run_jsss {
    my ($dir, @args) = @_;
    my $cwd = getcwd();
    chdir $dir or die "chdir $dir: $!";
    my ($out, $err, $exit) = capture {
        my $status = eval {Spreadsheet::JSSS::CLI->run(argv => [@args], pod_file => $pod)};
        print STDERR "died: $@" unless defined $status;
        $status // 255;
    };
    chdir $cwd or die "chdir $cwd: $!";
    return ($exit, $out, $err);
}

sub transcript {
    my ($exit, $out, $err) = @_;
    return "exit: $exit\n" . $out . (length $err ? "stderr:\n$err" : '');
}

# File name => [inode, bytes] for every file below $dir.
sub snapshot {
    my ($dir) = @_;
    my %files;
    find(
        {   no_chdir => 1,
            wanted   => sub {
                return if -d $_;
                $files{path($_)->relative($dir)->stringify} = [(stat $_)[1], path($_)->slurp_raw];
            }
        },
        "$dir"
    );
    return \%files;
}

sub lines_of {
    my ($file) = @_;
    return [split /(?<=\n)/, path($file)->slurp_raw];
}

# Number of lines that differ between the input and the result workbook.
sub changed_lines {
    my ($input, $result) = @_;
    my $changed = 0;
    for my $file (sort map {$_->basename} $input->children(qr/\.jsonl\z/)) {
        my $before = lines_of($input->child($file));
        my $after  = lines_of($result->child($file));
        is(scalar @$after, scalar @$before, "$file keeps its line count");
        $changed += grep {$before->[$_] ne ($after->[$_] // '')} 0 .. $#$before;
    }
    return $changed;
}

sub run_case {
    my ($args_file) = @_;
    my $dir  = $args_file->parent;
    my $name = $args_file->basename(qr/\.args/);
    die "Invalid case name $name\n" unless $name =~ /\A[a-z0-9_]+\z/;
    my @args = split /\n/, $args_file->slurp_raw;
    die "Empty $args_file\n" unless @args;

    my $run_dir = $dir;
    my $recalc  = $args[0] eq 'recalc';
    my ($input, $result);
    if ($args[0] eq 'convert') {
        my $target = $dir->child("$name.result");
        $target->remove_tree({safe => 0});
        $target->mkpath;
        my $existing = $dir->child("$name.existing");
        dircopy("$existing", "$target") or die "Copy $existing: $!\n" if -d $existing;
        # A blank line separates the commands of a chained case.
        my @commands = map {[split /\n/]} split /\n\n+/, $args_file->slurp_raw;
        $dir->child("$name.expected")->spew_raw(join '', map {transcript(run_jsss($run_dir, @$_))} @commands);
        Test::JSSS::Dump->replace_binaries($target);
        # An empty directory cannot be checked in, so it is no expectation.
        $target->remove_tree unless $target->children;
        return;
    }
    if ($recalc) {
        $input   = $dir->child("$name.jsss");
        $run_dir = $dir->child("$name.result");
        # Distribution archives hold read-only files; File::Path's safe
        # mode would keep them.
        $run_dir->remove_tree({safe => 0});
        $run_dir->mkpath;
        $result = $run_dir->child("$name.jsss");
        dircopy("$input", "$result") or die "Copy $input: $!\n" if -d $input;
    }

    my ($exit, $out, $err) = run_jsss($run_dir, @args);
    $dir->child("$name.expected")->spew_raw(transcript($exit, $out, $err));
    return unless $recalc && -d $result;

    my $changed = changed_lines($input, $result);
    my $updated = 0;
    $updated += $1 while $err =~ /^\S+: (\d+) rows? updated$/mg;
    is($changed, $updated, 'changed lines match the reported updates');

    my $before = snapshot($result);
    my (undef, undef, $err2) = run_jsss($run_dir, @args);
    unlike($err2, qr/updated$/m, 'second recalc reports no update');
    is_deeply(snapshot($result), $before, 'second recalc leaves every file untouched');
}

# TEST_FILTER=05_headers/ runs (and with FIXIT regenerates) one group only.
my $filter = $ENV{TEST_FILTER};
$filter =~ s{/\z}{} if defined $filter;
my @groups = sort grep {$_->is_dir && (!defined $filter || $_->basename eq $filter)} $root->children;
ok(@groups > 0, 'fixture groups discovered');
for my $src_dir (@groups) {
    subtest $src_dir->basename => sub {
        my $tmp_obj = temp_copy_ok("$src_dir", "copy fixtures to temporary directory");
        my $tmp_dir = path("$tmp_obj");
        my @cases   = sort $tmp_dir->children(qr/\.args\z/);
        ok(@cases > 0, 'fixture cases discovered');
        for my $case (@cases) {
            subtest $case->basename => sub {
                my $ok    = eval {run_case($case); 1};
                my $error = $@;
                ok($ok, 'fixture executes') or diag "$case: $error";
            };
        }
        is_dir("$tmp_dir", "$src_dir", $src_dir->basename . ' fixtures as expected', [], 'verbose');
    };
}
done_testing;
