use strict;
use warnings;
use Test::More;
use File::Copy::Recursive qw(dircopy);
use File::Temp            qw(tempdir);
use JSON::PP;
use Path::Tiny            qw(path);
use Spreadsheet::JSSS;
use Spreadsheet::JSSS::Format;

# The format registry: dropping a format is deleting its file, and a format
# module elsewhere in @INC is never loaded.

my $probe = 'use Spreadsheet::JSSS; use Spreadsheet::JSSS::CLI; use Spreadsheet::JSSS::Format;'
    . ' print join q{ }, map {$_->suffix} Spreadsheet::JSSS::Format->formats;'
    . ' print q{ stray-loaded} if $main::STRAY;';

sub formats_with {
    my (@inc) = @_;
    # A failed probe puts its error into the compared output.
    return scalar `$^X @{[map {"-I$_"} @inc]} -e '$probe' 2>&1`;
}

my $all = formats_with('lib');
is($all, '.jsss.zip .jsss .xlsx .ods .xls', 'longest suffix first');

for my $class (qw(XLSX XLS ODS)) {
    my $copy = tempdir(CLEANUP => 1);
    dircopy('lib', $copy) or die "copy lib: $!";
    path("$copy/Spreadsheet/JSSS/Format/$class.pm")->remove;
    my $out = formats_with($copy);
    my $suffix = '.' . lc $class;
    is($out, join(' ', grep {$_ ne $suffix} split / /, $all), "$class removed: format gone, others stay");
}

my $stray = tempdir(CLEANUP => 1);
path("$stray/Spreadsheet/JSSS/Format/Stray.pm")->touchpath->spew(<<'PERL');
package Spreadsheet::JSSS::Format::Stray;
$main::STRAY = 1;
sub suffix {'.stray'}
1;
PERL
is(formats_with('lib', $stray), $all, 'a format module in another @INC directory is not loaded');

# The same price list saved as XLS, XLSX and ODS imports to the same
# worksheet; each format is skipped when its module is missing.
{
    my %have   = map {$_->suffix => 1} Spreadsheet::JSSS::Format->formats;
    my $dir    = tempdir(CLEANUP => 1);
    my %import = (
        xls  => 't/fixtures/20_roundtrip/pricelist.xls',
        xlsx => 't/fixtures/20_roundtrip/pricelist.xlsx',
        ods  => 't/fixtures/19_ods/pricelist.ods',
    );
    my %lines;
    for my $format (sort keys %import) {
        next unless $have{".$format"};
        Spreadsheet::JSSS->convert($import{$format}, "$dir/$format.jsss");
        $lines{$format} = [split /\n/, path("$dir/$format.jsss/blades.jsonl")->slurp_utf8];
    }
    SKIP: {
        skip 'XLS or XLSX format missing', 1 unless $lines{xls} && $lines{xlsx};
        is_deeply($lines{xlsx}, $lines{xls}, 'pricelist: XLSX and XLS import agree');
    }
    SKIP: {
        my ($other) = grep {$lines{$_}} qw(xls xlsx);
        skip 'ODS format or a format to compare with missing', 2 unless $lines{ods} && $other;
        # LibreOffice saves column D without the text format "@".
        my $header = sub {[map {{width => $_->{width}, formula => $_->{formula}, scale => $_->{scale}}} @{JSON::PP->new->decode($_[0])}]};
        my ($ods, $ref) = @lines{'ods', $other};
        is_deeply($header->($ods->[0]), $header->($ref->[0]), "pricelist: ODS and \U$other\E import agree on widths, scales, formulas");
        is_deeply([@$ods[1 .. $#$ods]], [@$ref[1 .. $#$ref]], "pricelist: ODS and \U$other\E import agree on the data rows");
    }
}

done_testing;
