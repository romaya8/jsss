#!/usr/bin/env perl
# Writes the source spreadsheets of t/fixtures/19_ods with LibreOffice
# (soffice), so that they are serialized as LibreOffice writes ODS. Run from
# the repository root after changing this script and commit the files; see
# "Conversion Cases" in docs/jsss/fixtures.md.
use strict;
use warnings;
use utf8;
use File::Copy qw(copy);
use File::Temp qw(tempdir);

my $dir     = 't/fixtures/19_ods';
my $scratch = tempdir(CLEANUP => 1);

my $head = <<'XML';
<?xml version="1.0" encoding="UTF-8"?>
<office:document xmlns:office="urn:oasis:names:tc:opendocument:xmlns:office:1.0"
 xmlns:style="urn:oasis:names:tc:opendocument:xmlns:style:1.0"
 xmlns:text="urn:oasis:names:tc:opendocument:xmlns:text:1.0"
 xmlns:table="urn:oasis:names:tc:opendocument:xmlns:table:1.0"
 xmlns:number="urn:oasis:names:tc:opendocument:xmlns:datastyle:1.0"
 xmlns:fo="urn:oasis:names:tc:opendocument:xmlns:xsl-fo-compatible:1.0"
 xmlns:of="urn:oasis:names:tc:opendocument:xmlns:of:1.2"
 office:version="1.3" office:mimetype="application/vnd.oasis.opendocument.spreadsheet">
<office:automatic-styles>
 <number:currency-style style:name="EUR"><number:number number:decimal-places="2" number:min-decimal-places="2" number:min-integer-digits="1" number:grouping="true"/><number:text> </number:text><number:currency-symbol number:language="de" number:country="DE">€</number:currency-symbol></number:currency-style>
 <number:currency-style style:name="USD"><number:currency-symbol number:language="en" number:country="US">$</number:currency-symbol><number:number number:decimal-places="2" number:min-decimal-places="2" number:min-integer-digits="1" number:grouping="true"/></number:currency-style>
 <number:percentage-style style:name="PCT"><number:number number:decimal-places="2" number:min-decimal-places="2" number:min-integer-digits="1"/><number:text>%</number:text></number:percentage-style>
 <number:date-style style:name="DAY"><number:year number:style="long"/><number:text>-</number:text><number:month number:style="long"/><number:text>-</number:text><number:day number:style="long"/></number:date-style>
 <number:date-style style:name="STAMP"><number:day number:style="long"/><number:text>.</number:text><number:month number:style="long"/><number:text>.</number:text><number:year number:style="long"/><number:text> </number:text><number:hours number:style="long"/><number:text>:</number:text><number:minutes number:style="long"/><number:text>:</number:text><number:seconds number:style="long"/></number:date-style>
 <number:time-style style:name="CLOCK"><number:hours number:style="long"/><number:text>:</number:text><number:minutes number:style="long"/><number:text>:</number:text><number:seconds number:style="long"/></number:time-style>
 <number:number-style style:name="ONE"><number:number number:decimal-places="1" number:min-decimal-places="1" number:min-integer-digits="1"/></number:number-style>
 <style:style style:name="eur" style:family="table-cell" style:data-style-name="EUR"/>
 <style:style style:name="usd" style:family="table-cell" style:data-style-name="USD"/>
 <style:style style:name="pct" style:family="table-cell" style:data-style-name="PCT"/>
 <style:style style:name="day" style:family="table-cell" style:data-style-name="DAY"/>
 <style:style style:name="stamp" style:family="table-cell" style:data-style-name="STAMP"/>
 <style:style style:name="clock" style:family="table-cell" style:data-style-name="CLOCK"/>
 <style:style style:name="one" style:family="table-cell" style:data-style-name="ONE"/>
</office:automatic-styles>
<office:body><office:spreadsheet>
XML
my $tail = "</office:spreadsheet></office:body></office:document>\n";

sub text   {qq(<table:table-cell office:value-type="string"><text:p>$_[0]</text:p></table:table-cell>)}
sub float  {qq(<table:table-cell office:value-type="float" office:value="$_[0]"/>)}
sub row    {'<table:table-row>' . join('', @_) . "</table:table-row>\n"}

my %fods;

# Typed values; the currency comes from the column's default cell style.
$fods{types} = $head . '<table:table table:name="Prüfung">'
    . '<table:table-column/><table:table-column table:default-cell-style-name="eur"/>'
    . '<table:table-column table:number-columns-repeated="8"/>' . "\n"
    . row(map {text($_)} qw(SKU Price Qty Total Rate Day When At Flag Note))
    . row(text('0815'),
        '<table:table-cell office:value-type="currency" office:currency="EUR" office:value="19.99"/>',
        float(3),
        '<table:table-cell table:style-name="eur" table:formula="of:=[.B2]*[.C2]" office:value-type="currency" office:currency="EUR" office:value="59.97"/>',
        '<table:table-cell table:style-name="pct" office:value-type="percentage" office:value="0.2535"/>',
        '<table:table-cell table:style-name="day" office:value-type="date" office:date-value="2026-12-07"/>',
        '<table:table-cell table:style-name="stamp" office:value-type="date" office:date-value="2026-12-07T13:40:05"/>',
        '<table:table-cell table:style-name="clock" office:value-type="time" office:time-value="PT13H40M05S"/>',
        '<table:table-cell office:value-type="boolean" office:boolean-value="true"/>',
        '<table:table-cell office:value-type="string"><text:p>two<text:s text:c="2"/>spaces</text:p><text:p>second line</text:p></table:table-cell>')
    . row(text('Bürste'),
        '<table:table-cell office:value-type="currency" office:currency="EUR" office:value="1.5"/>',
        float(2),
        '<table:table-cell table:style-name="eur" table:formula="of:=[.B3]*[.C3]" office:value-type="currency" office:currency="EUR" office:value="3"/>',
        '<table:table-cell table:style-name="pct" office:value-type="percentage" office:value="0.1"/>',
        '<table:table-cell table:number-columns-repeated="3"/>',
        '<table:table-cell office:value-type="boolean" office:boolean-value="false"/>')
    . '</table:table><table:table table:name="Empty"><table:table-column/><table:table-row><table:table-cell/></table:table-row></table:table>'
    . $tail;

# A currency named only by office:currency, an error result, a cross-sheet
# formula, and repeated rows and cells.
$fods{shared} = $head . '<table:table table:name="Orders"><table:table-column table:number-columns-repeated="6"/>' . "\n"
    . row(map {text($_)} qw(Item Price Count Total Weight Check))
    . row(text('pen'),
        '<table:table-cell table:style-name="usd" office:value-type="currency" office:currency="USD" office:value="1.25"/>',
        float(4),
        '<table:table-cell table:style-name="usd" table:formula="of:=[.B2]*[.C2]" office:value-type="currency" office:currency="USD" office:value="5"/>',
        '<table:table-cell table:style-name="one" office:value-type="float" office:value="0.5"/>',
        '<table:table-cell table:formula="of:=[.A2]/0" office:value-type="float" office:value="0"/>')
    . row(text('cap'),
        '<table:table-cell table:style-name="usd" office:value-type="currency" office:currency="USD" office:value="2.5"/>',
        float(2),
        '<table:table-cell table:style-name="usd" table:formula="of:=[.B3]*[.C3]" office:value-type="currency" office:currency="USD" office:value="5"/>',
        '<table:table-cell table:style-name="one" table:formula="of:=[$Rates.A1]" office:value-type="float" office:value="1.5"/>')
    . '</table:table><table:table table:name="Stock"><table:table-column table:number-columns-repeated="3"/>'
    . row(map {text($_)} qw(Item Min Max))
    . '<table:table-row table:number-rows-repeated="3">' . text('bolt')
    . '<table:table-cell table:number-columns-repeated="2" office:value-type="float" office:value="5"/></table:table-row>'
    . '</table:table><table:table table:name="Rates"><table:table-column/>'
    . row('<table:table-cell office:value-type="float" office:value="1.5"/>') . '</table:table>'
    . $tail;

for my $name (sort keys %fods) {
    open my $fh, '>:encoding(UTF-8)', "$scratch/$name.fods" or die;
    print {$fh} $fods{$name};
    close $fh or die;
}
copy("$dir/../17_xlsx/features.xlsx", "$scratch/features.xlsx") or die "cannot copy features.xlsx: $!\n";
system('soffice', "-env:UserInstallation=file://$scratch/profile", '--headless', '--convert-to', 'ods',
    '--outdir', $dir, map {"$scratch/$_"} 'types.fods', 'shared.fods', 'features.xlsx') == 0
    or die "soffice failed\n";
