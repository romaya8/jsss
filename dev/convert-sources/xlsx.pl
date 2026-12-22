#!/usr/bin/env perl
# Writes the source spreadsheets of t/fixtures/17_xlsx. Run from the
# repository root after changing this script and commit the files; see
# "Conversion Cases" in docs/jsss/fixtures.md.
use strict;
use warnings;
use utf8;
use Archive::Zip qw(:ERROR_CODES :CONSTANTS);
use Excel::Writer::XLSX;

my $dir = 't/fixtures/17_xlsx';

# A workbook with a fixed creation time, so that a rerun writes the same
# bytes; Excel::Writer::XLSX already fixes the times of the zip members.
sub book {
    my ($file) = @_;
    my $book = Excel::Writer::XLSX->new($file) or die "cannot write $file\n";
    $book->set_properties(created => [gmtime 1_796_650_600]);    # 2026-12-07T13:36:40Z
    return $book;
}

# Typed values as Excel::Writer::XLSX writes them.
{
    my $book  = book("$dir/types.xlsx");
    my $sheet = $book->add_worksheet('Prüfung');
    my %f     = (
        euro    => $book->add_format(num_format => '#,##0.00 [$€-407]'),
        percent => $book->add_format(num_format => '0.00%'),
        date    => $book->add_format(num_format => 'yyyy-mm-dd'),
        stamp   => $book->add_format(num_format => 'yyyy-mm-dd hh:mm:ss'),
        time    => $book->add_format(num_format => 'hh:mm'),
    );
    $sheet->write_row(0, 0, ['SKU', 'Price', 'Qty', 'Total', 'Rate', 'Day', 'When', 'At', 'Flag']);
    $sheet->write_string(1, 0, '0815');
    $sheet->write_number(1, 1, 19.99, $f{euro});
    $sheet->write_number(1, 2, 3);
    $sheet->write_formula(1, 3, '=B2*C2', $f{euro}, 59.97);
    $sheet->write_number(1, 4, 0.2535, $f{percent});
    $sheet->write_date_time(1, 5, '2026-12-07T', $f{date});
    $sheet->write_date_time(1, 6, '2026-12-07T13:40:05', $f{stamp});
    $sheet->write_date_time(1, 7, 'T13:40', $f{time});
    $sheet->write_boolean(1, 8, 1);
    $sheet->write_string(2, 0, 'A-1');
    $sheet->write_number(2, 1, 1.5, $f{euro});
    $sheet->write_number(2, 2, 2);
    $sheet->write_formula(2, 3, '=B3*C3', $f{euro}, 3);
    $sheet->write_number(2, 4, 0.1, $f{percent});
    $sheet->write_boolean(2, 8, 0);
    $book->add_worksheet('Empty');
    $book->close or die;
}

# Features without a JSSS representation.
{
    my $book  = book("$dir/features.xlsx");
    my $sheet = $book->add_worksheet('Report');
    $sheet->write_row(0, 0, ['Item', 'Amount']);
    $sheet->write_row(1, 0, ['a', 1]);
    $sheet->write_row(2, 0, ['b', 2]);
    $sheet->write(3, 0, 'bold', $book->add_format(bold => 1));
    $sheet->write_comment(1, 0, 'a note');
    $sheet->merge_range(5, 0, 5, 1, 'merged', $book->add_format);
    $sheet->conditional_formatting('B2:B3', {type => 'cell', criteria => '>', value => 1,
        format => $book->add_format(color => 'red')});
    $sheet->data_validation('B2:B3', {validate => 'integer', criteria => '>', value => 0});
    $sheet->write_formula(2, 2, '=SUM(B2:B3)', undef, 3);
    my $chart = $book->add_chart(type => 'column', embedded => 1);
    $chart->add_series(values => '=Report!$B$2:$B$3');
    $sheet->insert_chart('E2', $chart);
    $book->close or die;
}

# Formula columns with more decimals than their number format 0.00.
{
    my $book  = book("$dir/rounding.xlsx");
    my $cents = $book->add_format(num_format => '0.00');
    # A function: not translatable, so not rounded.
    my $sheet = $book->add_worksheet('Average');
    $sheet->write_row(0, 0, ['Item', 'Avg', 'A', 'B']);
    for my $r (1 .. 3) {
        $sheet->write_row($r, 0, ["item$r"]);
        $sheet->write_row($r, 2, [$r, $r + 1]);
        $sheet->write_formula($r, 1, '=AVERAGE(C' . ($r + 1) . ':D' . ($r + 1) . ')/3', $cents, ($r + $r + 1) / 2 / 3);
    }
    # Cached values the formula does not give.
    $sheet = $book->add_worksheet('Mismatch');
    $sheet->write_row(0, 0, ['Item', 'Net', 'Gross']);
    for my $r (1 .. 3) {
        $sheet->write_row($r, 0, ["item$r"]);
        $sheet->write_formula($r, 1, '=C' . ($r + 1) . '/1.2', $cents, 0.23456 + $r);
        $sheet->write_number($r, 2, 12 * $r, $cents);
    }
    # Rounded results beyond the integer range.
    $sheet = $book->add_worksheet('Range');
    $sheet->write_row(0, 0, ['Item', 'Big', 'A']);
    for my $r (1 .. 3) {
        $sheet->write_row($r, 0, ["item$r", undef, $r]);
        $sheet->write_formula($r, 1, '=C' . ($r + 1) . '*1e14/3', $cents, $r * 1e14 / 3);
    }
    # Formula columns left of the rounded column they refer to: one with
    # more decimals than its format (Double), one without (Triple).
    $sheet = $book->add_worksheet('Order');
    $sheet->write_row(0, 0, ['Item', 'Double', 'Triple', 'Net', 'Gross']);
    for my $r (1 .. 3) {
        my $gross = (20, 10, 7)[$r - 1];
        $sheet->write_row($r, 0, ["item$r"]);
        $sheet->write_formula($r, 1, '=D' . ($r + 1) . '*2', $cents, $gross / 1.2 * 2);
        $sheet->write_formula($r, 2, '=D' . ($r + 1) . '*3', $cents, $gross / 1.2 * 3);
        $sheet->write_formula($r, 3, '=E' . ($r + 1) . '/1.2', $cents, $gross / 1.2);
        $sheet->write_number($r, 4, $gross, $cents);
    }
    # A formula filled down past the data: cached 0 on empty rows.
    $sheet = $book->add_worksheet('Filldown');
    $sheet->write_row(0, 0, ['Item', 'Net', 'Gross']);
    for my $r (1 .. 5) {
        my $gross = $r <= 3 ? 12 * $r : undef;
        $sheet->write_row($r, 0, ["item$r", undef, $gross]) if $gross;
        $sheet->write_formula($r, 1, '=C' . ($r + 1) . '/1.2', undef, $gross ? $gross / 1.2 : 0);
    }
    $book->close or die;
}

# A title cell above the header is not a header.
{
    my $book  = book("$dir/title.xlsx");
    my $sheet = $book->add_worksheet('Stock');
    $sheet->write_string(0, 0, 'Stock list 2026');
    $sheet->write_row(1, 0, ['Item', 'Qty']);
    $sheet->write_row($_, 0, ["item$_", $_]) for 2 .. 3;
    $sheet = $book->add_worksheet('Contacts');
    $sheet->write_string(0, 0, 'Contacts');
    $sheet->write_row(1, 0, ['Name', 'Email']);
    $sheet->write_row($_, 0, ["n$_", "e$_\@example.org"]) for 2 .. 3;
    $book->close or die;
}

# Parts as Excel writes them: a shared formula filled down, booleans,
# errors and an inline string. Excel::Writer::XLSX writes none of these.
{
    my $ns   = 'http://schemas.openxmlformats.org/spreadsheetml/2006/main';
    my $rel  = 'http://schemas.openxmlformats.org/officeDocument/2006/relationships';
    my $pkg  = 'http://schemas.openxmlformats.org/package/2006/relationships';
    my $head = qq(<?xml version="1.0" encoding="UTF-8" standalone="yes"?>\n);
    my %parts = (
        '[Content_Types].xml' => $head
            . '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
            . '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
            . '<Default Extension="xml" ContentType="application/xml"/>'
            . '<Override PartName="/xl/workbook.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.sheet.main+xml"/>'
            . '<Override PartName="/xl/worksheets/sheet1.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.worksheet+xml"/>'
            . '<Override PartName="/xl/styles.xml" ContentType="application/vnd.openxmlformats-officedocument.spreadsheetml.styles+xml"/>'
            . '</Types>',
        '_rels/.rels' => $head . qq(<Relationships xmlns="$pkg">)
            . qq(<Relationship Id="rId1" Type="$rel/officeDocument" Target="xl/workbook.xml"/></Relationships>),
        'xl/workbook.xml' => $head . qq(<workbook xmlns="$ns" xmlns:r="$rel"><workbookPr date1904="1"/>)
            . '<sheets><sheet name="Orders" sheetId="1" r:id="rId1"/></sheets></workbook>',
        'xl/_rels/workbook.xml.rels' => $head . qq(<Relationships xmlns="$pkg">)
            . qq(<Relationship Id="rId1" Type="$rel/worksheet" Target="worksheets/sheet1.xml"/>)
            . qq(<Relationship Id="rId2" Type="$rel/styles" Target="styles.xml"/></Relationships>),
        'xl/styles.xml' => $head . qq(<styleSheet xmlns="$ns"><numFmts count="1"><numFmt numFmtId="164" formatCode="0.0"/></numFmts>)
            . '<fonts count="1"><font/></fonts><fills count="1"><fill/></fills><borders count="1"><border/></borders>'
            . '<cellXfs count="3"><xf numFmtId="0" fontId="0" fillId="0" borderId="0"/>'
            . '<xf numFmtId="164" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/>'
            . '<xf numFmtId="14" fontId="0" fillId="0" borderId="0" applyNumberFormat="1"/></cellXfs></styleSheet>',
        'xl/worksheets/sheet1.xml' => $head . qq(<worksheet xmlns="$ns"><sheetData>)
            . '<row r="1"><c r="A1" t="inlineStr"><is><t>Weight</t></is></c><c r="B1" t="inlineStr"><is><t>Count</t></is></c>'
            . '<c r="C1" t="inlineStr"><is><r><t>To</t></r><r><t>tal</t></r></is></c><c r="D1" t="inlineStr"><is><t>Paid</t></is></c>'
            . '<c r="E1" t="inlineStr"><is><t>Ratio</t></is></c><c r="F1" t="inlineStr"><is><t>Day</t></is></c></row>'
            . '<row r="2"><c r="A2" s="1"><v>1.5</v></c><c r="B2"><v>2</v></c><c r="C2" s="1"><f t="shared" ref="C2:C4" si="0">A2*B2</f><v>3</v></c>'
            . '<c r="D2" t="b"><v>1</v></c><c r="E2" t="e"><f>A2/0</f><v>#DIV/0!</v></c><c r="F2" s="2"><v>0</v></c></row>'
            . '<row r="3"><c r="A3" s="1"><v>2.5</v></c><c r="B3"><v>4</v></c><c r="C3" s="1"><f t="shared" si="0"/><v>10</v></c>'
            . '<c r="D3" t="b"><v>0</v></c><c r="E3"><v>0.25</v></c><c r="F3" s="2"><v>1</v></c></row>'
            . '<row r="4"><c r="A4" s="1"><v>0.5</v></c><c r="B4"><v>8</v></c><c r="C4" s="1"><f t="shared" si="0"/><v>4</v></c></row>'
            . '</sheetData></worksheet>',
    );
    my $zip = Archive::Zip->new;
    for my $name (sort keys %parts) {
        my $member = $zip->addString($parts{$name}, $name);
        $member->desiredCompressionMethod(COMPRESSION_DEFLATED);
        $member->setLastModFileDateTimeFromUnix(1_700_000_000);
    }
    $zip->writeToFileNamed("$dir/shared.xlsx") == AZ_OK or die "cannot write shared.xlsx\n";
}
