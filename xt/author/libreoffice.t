use strict;
use warnings;
use Test::More;
use File::Temp qw(tempdir);
use Path::Tiny qw(path);
use Spreadsheet::JSSS;

# LibreOffice recalculates the formulas of exported XLSX and XLS files; the
# results must equal the cached values the exporter wrote. The fixture dumps
# show formulas and cached values but cannot evaluate them.

plan skip_all => 'soffice (LibreOffice) not found' unless system('soffice --version >/dev/null 2>&1') == 0;

my $dir = tempdir(CLEANUP => 1);

# LibreOffice keeps cached OOXML results unless told to recalculate on load.
path("$dir/profile/user/registrymodifications.xcu")->touchpath->spew(<<'XML');
<?xml version="1.0" encoding="UTF-8"?>
<oor:items xmlns:oor="http://openoffice.org/2001/registry" xmlns:xs="http://www.w3.org/2001/XMLSchema" xmlns:xsi="http://www.w3.org/2001/XMLSchema-instance">
<item oor:path="/org.openoffice.Office.Calc/Formula/Load"><prop oor:name="OOXMLRecalcMode" oor:op="fuse"><value>0</value></prop></item>
</oor:items>
XML

# Rows of the recalculated first worksheet as CSV fields.
sub recalculated {
    my ($file) = @_;
    my $out = "$dir/out";
    # soffice reports each conversion on standard output, which is TAP here.
    open my $stdout, '>&', \*STDOUT or die "dup STDOUT: $!";
    open STDOUT, '>', '/dev/null' or die "redirect STDOUT: $!";
    my $status = system('soffice', "-env:UserInstallation=file://$dir/profile", '--headless', '--convert-to', 'csv',
        '--outdir', $out, $file);
    open STDOUT, '>&', $stdout or die "restore STDOUT: $!";
    die "soffice failed for $file\n" unless $status == 0;
    my $csv = path($out, path($file)->basename(qr/\.[^.]+\z/) . '.csv');
    return [map {[split /,/]} $csv->lines({chomp => 1})];
}

{
    require Excel::Writer::XLSX;
    my $book  = Excel::Writer::XLSX->new("$dir/probe.xlsx");
    my $sheet = $book->add_worksheet('S');
    $sheet->write_number(0, 0, 2);
    $sheet->write_formula(0, 1, '=A1*3', undef, 999);
    $book->close;
    is(recalculated("$dir/probe.xlsx")->[0][1], 6, 'LibreOffice recalculates instead of showing cached values');
}

my $source = 't/fixtures/20_roundtrip/inventory.jsss';
for my $suffix (qw(xlsx xls)) {
    my $target = "$dir/inventory_$suffix.$suffix";
    my $result = Spreadsheet::JSSS->convert($source, $target);
    ok(!grep({$_->is_error} @$result), "export to $suffix");
    my $rows = recalculated($target);
    # Total = ROUND(price*100*qty,0)/100 and Pieces = qty*2, with an override qty*3.
    is_deeply([map {[0 + $_->[3], 0 + $_->[4]]} @$rows[1, 2]], [[59.97, 6], [3, 6]],
        "$suffix formulas recalculate to the exported cached values");
}

done_testing;
