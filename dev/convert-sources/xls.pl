#!/usr/bin/env perl
# Writes the source spreadsheets of t/fixtures/18_xls. Run from the
# repository root after changing this script and commit the files; see
# "Conversion Cases" in docs/jsss/fixtures.md.
use strict;
use warnings;
use utf8;
use File::Temp qw(tempdir);
use Spreadsheet::WriteExcel;

my $dir = 't/fixtures/18_xls';

# Spreadsheet::WriteExcel has no boolean cell; this is its BOOLERR record.
sub write_boolean {
    my ($sheet, $row, $column, $value) = @_;
    $sheet->_append(pack('vv', 0x0205, 8), pack('vvvCC', $row, $column, $sheet->_XF($row, $column), $value ? 1 : 0, 0));
    return;
}

# Typed values and formula cells, whose formulas XLS import cannot read.
{
    my $book  = Spreadsheet::WriteExcel->new("$dir/types.xls") or die;
    my $sheet = $book->add_worksheet('Prüfung');
    my %f     = (
        euro    => $book->add_format(num_format => '#,##0.00 [$€-407]'),
        percent => $book->add_format(num_format => '0.00%'),
        date    => $book->add_format(num_format => 'yyyy-mm-dd'),
        stamp   => $book->add_format(num_format => 'yyyy-mm-dd hh:mm:ss'),
        time    => $book->add_format(num_format => 'hh:mm'),
    );
    $sheet->write_row(0, 0, ['SKU', 'Price', 'Qty', 'Total', 'Rate', 'Day', 'When', 'At', 'Flag', 'Check']);
    $sheet->write_string(1, 0, '0815');
    $sheet->write_number(1, 1, 19.99, $f{euro});
    $sheet->write_number(1, 2, 3);
    $sheet->write_formula(1, 3, '=B2*C2', $f{euro}, 59.97);
    $sheet->write_number(1, 4, 0.2535, $f{percent});
    $sheet->write_date_time(1, 5, '2026-12-07T', $f{date});
    $sheet->write_date_time(1, 6, '2026-12-07T13:40:05', $f{stamp});
    $sheet->write_date_time(1, 7, 'T13:40', $f{time});
    write_boolean($sheet, 1, 8, 1);
    $sheet->write_formula(1, 9, '=C2>1', undef, 'TRUE');
    $sheet->write_string(2, 0, 'Bürste');
    $sheet->write_number(2, 1, 1.5, $f{euro});
    $sheet->write_number(2, 2, 2);
    $sheet->write_formula(2, 3, '=B3*C3', $f{euro}, 3);
    $sheet->write_number(2, 4, 0.1, $f{percent});
    write_boolean($sheet, 2, 8, 0);
    $sheet->write_formula(2, 9, '=1/0', undef, '#DIV/0!');
    $book->add_worksheet('Empty');
    $book->close or die;
}

# Features without a JSSS representation, and the 1904 date system.
{
    my $scratch = tempdir(CLEANUP => 1);
    # A 1×1 24-bit BMP for insert_image.
    open my $bmp, '>:raw', "$scratch/dot.bmp" or die;
    print {$bmp} 'BM', pack('VvvV', 58, 0, 0, 54), pack('VVVvvVVVVVV', 40, 1, 1, 1, 24, 0, 4, 2835, 2835, 0, 0),
        "\xff\x00\x00\x00";
    close $bmp or die;

    my $book = Spreadsheet::WriteExcel->new("$dir/features.xls") or die;
    $book->set_1904;
    my $sheet = $book->add_worksheet('Report');
    $sheet->write_row(0, 0, ['Item', 'Amount', 'Day']);
    $sheet->write_row(1, 0, ['a', 1]);
    $sheet->write_date_time(1, 2, '1904-01-02T', $book->add_format(num_format => 'yyyy-mm-dd'));
    $sheet->write_row(2, 0, ['b', 2]);
    $sheet->write(3, 0, 'bold', $book->add_format(bold => 1));
    $sheet->write_comment(1, 0, 'a note');
    $sheet->merge_range(5, 0, 5, 1, 'merged', $book->add_format);
    $sheet->data_validation('B2:B3', {validate => 'integer', criteria => '>', value => 0});
    $sheet->insert_image('E2', "$scratch/dot.bmp");
    $book->close or die;
}
