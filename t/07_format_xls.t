use strict;
use warnings;
use utf8;
use Test::More;
use File::Temp qw(tempdir);
use Path::Tiny qw(path);
use Spreadsheet::JSSS;
use Spreadsheet::JSSS::Convert::Sheet;
use Spreadsheet::JSSS::Format::XLS;

# Format::XLS limits, failures and BIFF record scanning; conversions are in
# t/fixtures/18_xls.

my $dir   = tempdir(CLEANUP => 1);
my $types = 't/fixtures/18_xls/types.xls';

sub failure {
    my ($code) = @_;
    return eval {$code->(); 1} ? undef : ref $@ ? $@->message : "died: $@";
}

sub xls {
    my ($file, %limits) = @_;
    return Spreadsheet::JSSS::Format::XLS->new(path => $file, %limits);
}

sub sheet {
    my (%args) = @_;
    return Spreadsheet::JSSS::Convert::Sheet->new(file => 'x.jsss', %args);
}

is(failure(sub {xls($types, max_file_bytes => 1000)->read_sheets}), 'XLS file larger than 1000 bytes', 'file size limit');
is(failure(sub {xls($types, max_cells => 12)->read_sheets}), 'more than 12 cells', 'cell limit');
is(failure(sub {xls($types, max_rows => 2)->read_sheets}), 'more than 2 rows in worksheet Prüfung', 'row limit');
is(failure(sub {xls($types, max_columns => 3)->read_sheets}), 'more than 3 columns in worksheet Prüfung', 'column limit');
is(failure(sub {xls($types, max_text => 5)->read_sheets}), 'more than 5 characters of text and formulas', 'text limit');
# Sheets are counted before ParseExcel reads them, so before the cells.
is(failure(sub {xls($types, max_worksheets => 1, max_cells => 5)->read_sheets}), 'more than 1 worksheets',
    'worksheet limit');

# An XLS file whose Workbook stream $change rewrites; it gets the stream as
# $_[0]. The original has one worksheet S with A1 = 1 and $notes comments.
sub reworked {
    my ($name, $change, $notes) = @_;
    require Spreadsheet::WriteExcel;
    require OLE::Storage_Lite;
    my $book  = Spreadsheet::WriteExcel->new("$dir/$name.tmp");
    my $sheet = $book->add_worksheet('S');
    $sheet->write_number(0, 0, 1);
    $sheet->write_comment($_, 1, "note $_") for 0 .. ($notes // 0) - 1;
    $book->close;
    my $root = OLE::Storage_Lite->new("$dir/$name.tmp")->getPpsTree(1);
    my ($stream) = grep {OLE::Storage_Lite::Ucs2Asc($_->{Name}) eq 'Workbook'} @{$root->{Child}};
    my $data = $stream->{Data};
    $change->($data);
    OLE::Storage_Lite::PPS::Root->new(undef, undef, [OLE::Storage_Lite::PPS::File->new(OLE::Storage_Lite::Asc2Ucs('Workbook'), $data)])
        ->save("$dir/$name");
    return "$dir/$name";
}

# Offset of the first record of a type in a Workbook stream.
sub record_at {
    my ($data, $type) = @_;
    for (my $pos = 0; $pos + 4 <= length $data; $pos += 4 + unpack 'v', substr($data, $pos + 2, 2)) {
        return $pos if unpack('v', substr($data, $pos, 2)) == $type;
    }
    die "no record $type";
}

# ParseExcel makes a worksheet of every BoundSheet8 record, also of those in
# a worksheet substream.
my $hidden = reworked('hidden.xls', sub {
    substr($_[0], rindex($_[0], pack 'vv', 0x000A, 0), 0) = (pack('vv', 0x0085, 9) . pack('VCCCC', 0, 0, 0, 1, 0) . 'X') x 3;
});
is(failure(sub {xls($hidden, max_worksheets => 3)->read_sheets}), 'more than 3 worksheets', 'every BoundSheet8 record counts');

{
    # Worksheets sharing one substream: the substreams are scanned once.
    my $shared = reworked('shared.xls', sub {
        my $at  = record_at($_[0], 0x0085);
        my $old = substr($_[0], $at, 4 + unpack 'v', substr($_[0], $at + 2, 2));
        my $ply = unpack 'V', substr($old, 4, 4);
        my @new = map {my $name = sprintf 'S%04d', $_; pack('vv', 0x0085, 13) . pack('VCCCC', 0, 0, 0, 5, 0) . $name} 1 .. 3000;
        $ply += 17 * 3000 - length $old;
        substr($_, 4, 4) = pack 'V', $ply for @new;
        substr($_[0], $at, length $old) = join '', @new;
        substr($_[0], rindex($_[0], pack 'vv', 0x000A, 0), 0) = pack('vv', 0x1234, 0) x 30_000;
    });
    my $start = time;
    is(scalar @{xls($shared)->read_sheets}, 3000, 'worksheets sharing a substream');
    cmp_ok(time - $start, '<', 10, 'in time linear in the stream');
}

{
    # Structural: Notes count one at a time while
    # the substream is scanned, not after all are collected.
    my $notes = reworked('notes.xls', sub { }, 5);
    my @counts;
    no warnings 'redefine';
    my $count = \&Spreadsheet::JSSS::Format::count_cells;
    local *Spreadsheet::JSSS::Format::count_cells = sub {push @counts, $_[1]; goto &$count};
    xls($notes)->read_sheets;
    is_deeply([sort {$b <=> $a} @counts], [(1) x 6], 'a cell and five notes, each counted alone');
}

# Records added to the worksheet S, whose ranges and repeats ParseExcel
# would expand cell by cell.
sub with_records {
    my ($name, $records) = @_;
    return reworked($name, sub {substr($_[0], rindex($_[0], pack 'vv', 0x000A, 0), 0) = $records});
}
{
    my $merge = sub {with_records('merge.xls', record(0x00E5, pack 'v*', scalar @_, map {@$_} @_))};
    is(failure(sub {xls($merge->([0, 65_535, 0, 4_095]))->read_sheets}), 'invalid merged range in worksheet S', 'a merged range beyond the XLS grid');
    is(failure(sub {xls($merge->([1, 0, 0, 0]))->read_sheets}), 'invalid merged range in worksheet S', 'a reversed merged range');
    is(failure(sub {xls(with_records('short.xls', record(0x00E5, pack 'v*', 2, 0, 1, 0, 1)))->read_sheets}),
        'invalid merged range in worksheet S', 'a record that claims more merged ranges than it holds');
    my $start = time;
    my $full  = $merge->(([0, 65_535, 0, 255]) x 20);
    is(scalar(grep {$_->message eq 'merged cells A1:IV65536 not converted, value kept'} @{xls($full)->read_sheets->[0]->losses}), 20,
        'merged ranges of the whole grid');
    cmp_ok(time - $start, '<', 2, 'are not walked cell by cell');
    is(failure(sub {xls($full, max_cells => 11)->read_sheets}), 'more than 11 cells', 'merged ranges count as they are read');

    $start = time;
    my $link = with_records('link.xls', record(0x01B8, pack('v4', 0, 65_535, 0, 255) . pack('H*', 'd0c9ea79f9bace118c8200aa004ba90b')
        . pack('VV', 2, 8) . pack('V', 2) . "a\0\0\0") x 2);
    is(xls($link)->read_sheets->[0]->get(0, 0)->{value}, 1, 'a hyperlink on the whole grid');
    cmp_ok(time - $start, '<', 2, 'is not walked cell by cell');

    my @warnings;
    local $SIG{__WARN__} = sub {push @warnings, @_};
    $start = time;
    my $blank = with_records('blank.xls', record(0x00BE, pack 'v3', 0, 0, 65_535) x 10);
    is(scalar keys %{xls($blank)->read_sheets->[0]->cells}, 1, 'blank cell records that claim more cells than they hold');
    cmp_ok(time - $start, '<', 2, 'are read by their length');
    my $numbers = with_records('numbers.xls', record(0x00BD, pack 'v5', 0, 0, 0, 0, 65_535));
    is(failure(sub {xls($numbers)->read_sheets}), 'malformed MulRk record in worksheet S', 'a number record that claims more cells than it holds');
    is_deeply(\@warnings, [], 'no warnings');

    # ParseExcel handles many more records and expands some of their counts.
    {
        my @others = (0x001A, 0x001B, 0x007D, 0x0208, 0x7777);
        no warnings 'once';
        local @Spreadsheet::ParseExcel::ProcTbl{@others} = (sub {die "record handled\n"}) x @others;
        my $other = with_records('other.xls', join '', map {record($_, "\xFF" x 16)} @others);
        is(failure(sub {xls($other)->read_sheets}), undef, 'records the reader does not need are not handled');
    }
    {
        # A string with 65 535 formatting runs, used by 100 cells.
        my $runs = "\0" x (65_535 * 4);
        my $rich = record(0x00FC, pack('VV', 1, 1) . pack('vCv', 1, 8, 65_535) . 'a');
        $rich .= record(0x003C, substr $runs, 0, 8000, '') while length $runs;
        $rich .= record(0x003C, "\0" x 8000) . join '', map {record(0x00FD, pack 'v3V', $_, 1, 0, 0)} 0 .. 99;
        $start = time;
        my $cells = xls(with_records('rich.xls', $rich))->read_sheets->[0];
        is($cells->get(99, 1)->{value}, 'a', 'cells with a string of many formatting runs');
        cmp_ok(time - $start, '<', 4, 'do not expand the runs');
    }
    for my $style ([0x0031, "\0" x 16], [0x00E0, "\0" x 20]) {
        my $styles = with_records('styles.xls', record(@$style) x 50);
        is(failure(sub {xls($styles, max_styles => 49)->read_sheets}), 'more than 49 fonts or cell formats',
            sprintf 'record %04X counts as a font or cell format', $style->[0]);
    }

    my $strings = with_records('strings.xls', record(0x00FC, pack('VV', 1, 1) . "\0\0\0" x 20) . record(0x003C, "\0\0\0" x 20));
    is(failure(sub {xls($strings, max_cells => 30)->read_sheets}), 'more than 30 shared strings', 'shared strings count, also in a continuation');
}
{
    my $chart = record(0x0809, pack('vv', 0x0600, 0x20) . "\0" x 12) . record(0x000A, '');
    my $after = with_records('after_chart.xls', $chart . record(0x00E5, pack 'v5', 1, 3, 4, 0, 1));
    ok(scalar(grep {$_->message eq 'merged cells A4:B5 not converted, value kept'} @{xls($after)->read_sheets->[0]->losses}),
        'merged ranges after an embedded chart are reported');

    # No String record follows the formula, and no other cell.
    my $empty = reworked('empty.xls', sub {
        substr($_[0], record_at($_[0], 0x023E), 0) = record(0x0006, pack('v3', 1, 0, 0) . "\0" x 6 . "\xFF\xFF" . "\0" x 8);
    });
    my $sheet = xls($empty)->read_sheets->[0];
    is(($sheet->get(1, 0) // {})->{value}, '', 'a last cell whose formula gives an empty text');
    is_deeply([map {$_->as_string} @{$sheet->losses}], ["$empty:S:A: warning: formulas not available in XLS, values kept"],
        'and its formula is reported');
}
{
    # The reader uses raw values; formatting them costs cubic time in the
    # length of the number format.
    no warnings qw(redefine once);
    local *Spreadsheet::ParseExcel::FmtDefault::ExcelFmt = sub {die "value formatted\n"};
    is(failure(sub {xls($types)->read_sheets}), undef, 'values are not formatted');
    my $format = reworked('format.xls', sub {
        substr($_[0], record_at($_[0], 0x00E0), 0) = record(0x041E, pack('vvC', 200, 1025, 0) . '0' x 1025);
    });
    is(failure(sub {xls($format)->read_sheets}), 'number format longer than 1024 characters', 'number format limit');
}
{
    my $book = Spreadsheet::WriteExcel->new("$dir/inf.xls");
    $book->add_worksheet('S')->write_number(0, 0, 9**9**9);
    $book->close;
    is(failure(sub {xls("$dir/inf.xls")->read_sheets}), 'invalid number Inf in cell A1', 'numbers must be finite');
}

{
    # Text is UTF-16: characters beyond U+FFFF are surrogate pairs.
    my $file = "$dir/emoji.xls";
    my $book = Spreadsheet::WriteExcel->new($file);
    $book->add_worksheet("N\x{1F600}")->write_string(0, 0, "a\x{1F600}é");
    $book->close;
    my $sheet = xls($file)->read_sheets->[0];
    is($sheet->name, "N\x{1F600}", 'a worksheet name with an emoji');
    is($sheet->get(0, 0)->{value}, "a\x{1F600}é", 'a text with an emoji');
}

{
    # Cells are converted and counted while ParseExcel parses, not stored on
    # its worksheets first.
    require Spreadsheet::ParseExcel;
    no warnings qw(redefine once);
    local *Spreadsheet::ParseExcel::Worksheet::get_cell = sub {die "cells stored\n"};
    is(failure(sub {xls($types)->read_sheets}), undef, 'cells read while parsing');
}

open my $fh, '>', "$dir/text.xls" or die;
print {$fh} "not a spreadsheet\n";
close $fh;
like(failure(sub {xls("$dir/text.xls")->read_sheets}), qr/\Anot an XLS file: /, 'not an XLS file');

# A worksheet substream: BOF, records, an embedded chart substream, EOF.
sub record {pack('vv', $_[0], length $_[1]) . $_[1]}
sub obj    {record(0x005D, pack('vvv', 0x15, 0x12, $_[0]) . "\0" x 16)}
my $bof    = record(0x0809, pack('vv', 0x0600, 0x10) . "\0" x 12);
my $eof    = record(0x000A, '');
my $stream = $bof . record(0x001C, pack('vvvv', 3, 1, 0, 1)) . obj(0x19) . obj(0x14) . obj(0x02)
    . record(0x01B0, "\0" x 12) . record(0x01B2, "\0" x 18) . record(0x00B0, "\0" x 20)
    . record(0x0809, pack('vv', 0x0600, 0x20) . "\0" x 12) . record(0x001C, pack('vvvv', 9, 9, 0, 1)) . $eof
    . $eof . $bof . obj(0x08) . $eof;
my %scan = %{xls($types)->_scan_sheets(\$stream, {0 => 1})->{0}};
is_deeply([sort keys %{$scan{features}}], ['chart', 'conditional formatting', 'data validation', 'drawing', 'pivot table'],
    'worksheet features from records; comment boxes and drop-downs are none; the next substream is not read');
is_deeply($scan{comments}, [[3, 1]], 'comment cells from Note records outside the embedded chart');
{
    my $note = record(0x001C, pack('vvvv', 2, 0, 0, 1));
    is(failure(sub {xls($types, max_cells => 2)->_scan_sheets(\"$bof$note$eof", {0 => 3})}), 'more than 2 cells',
        'a Note counts once per worksheet of its substream');
    my $chart  = record(0x0809, pack('vv', 0x0600, 0x20) . "\0" x 12);
    my $nested = $bof . $chart . $bof . $note . $eof . $eof . $eof;
    my $second = length($bof . $chart);
    is_deeply(xls($types)->_scan_sheets(\$nested, {0 => 1, $second => 1})->{$second}{comments}, [[2, 0]],
        'a substream starting inside another is read from its own start');
}

my $globals = $bof
    . record(0x0085, pack('VCC', 0, 0, 2) . "\x01\x00C")
    . record(0x0085, pack('VCC', 0, 0, 6) . "\x01\x00M")
    . record(0x01AE, pack('vv', 1, 0x0401))
    . record(0x01AE, pack('vv', 1, 5) . "\x00x.xls") . $eof;
is_deeply({Spreadsheet::JSSS::Format::XLS::_globals(\$globals)},
    {chart => 1, macros => 1, 'external data connection' => 1}, 'chart sheets, VB modules and external workbooks');
my $self_only = $bof . record(0x01AE, pack('vv', 1, 0x0401)) . record(0x01AE, pack('vv', 1, 0x3A01)) . $eof;
is_deeply({Spreadsheet::JSSS::Format::XLS::_globals(\$self_only)}, {}, 'own and add-in references are no external link');

my $named = sheet(name => 'a[1]');
$named->set(0, 0, kind => 'string', value => 'x');
is(failure(sub {xls("$dir/name.xls")->write_sheets([$named], "$dir/name.xls")}),
    'worksheet name a[1] is not allowed in XLS', 'invalid worksheet name');
is(failure(sub {xls("$dir/tall.xls")->write_sheets([sheet(name => 'T', rows => 65_537)], "$dir/tall.xls")}),
    'more than 65536 rows in worksheet T, the XLS limit', 'too many rows for XLS');
is(failure(sub {xls("$dir/wide.xls")->write_sheets([sheet(name => 'W', columns => 257)], "$dir/wide.xls")}),
    'more than 256 columns in worksheet W, the XLS limit', 'too many columns for XLS');

my $long = sheet(name => 'L');
$long->set(1, 0, kind => 'string', value => 'x' x 32_768);
is(failure(sub {xls("$dir/long.xls")->write_sheets([$long], "$dir/long.xls")}),
    'text longer than XLS allows in cell A2 of worksheet L', 'text is not truncated');

my $old = sheet(name => 'D');
$old->set(1, 0, kind => 'date', value => '1899-12-31');
is(failure(sub {xls("$dir/old.xls")->write_sheets([$old], "$dir/old.xls")}),
    'date 1899-12-31 outside the XLS date range in cell A2 of worksheet D', 'date before 1900');

{
    # The converter gives Export the formula length XLS holds.
    my $book = path(tempdir(CLEANUP => 1))->child('long.jsss');
    $book->mkpath;
    $book->child('index.json')->spew_raw(qq({"format":"JSSS","version":"0.1","worksheets":[{"name":"L","file":"l.jsonl"}]}\n));
    my $formula = join '+', ('a') x 600;
    $book->child('l.jsonl')->spew_raw(qq([{"heading":1,"name":"a","type":"integer"},{"name":"b","type":"integer","formula":"$formula"}]\n[1,600]\n));
    my $result = Spreadsheet::JSSS->convert("$book", "$dir/long_formula.xls");
    is_deeply([map {$_->message} @$result], ['formula ' . substr($formula, 0, 100) . "\x{2026} not exported, values kept"],
        'an XLS formula longer than 1024 characters is not exported');
}

# BIFF8 formula tokens (MS-XLS 2.5.198) to A1 text, for the cell in
# row 3, column 5 (F4). Shared formulas use relative references.
{
    my $decode = sub {Spreadsheet::JSSS::Format::XLS::_formula(@_)};
    my $ref    = sub {my ($ptg, $row, $col, $flags) = @_; pack 'Cvv', $ptg, $row, $col | ($flags // 0xC000)};
    my $num    = sub {pack 'Cd<', 0x1F, $_[0]};
    my $int    = sub {pack 'Cv', 0x1E, $_[0]};
    my %op     = ('+' => "\x03", '-' => "\x04", '*' => "\x05", '/' => "\x06");
    is($decode->($ref->(0x24, 3, 6) . $num->(1.2) . $op{'/'}, 3, 5), 'G4/1.2', 'reference, number, division');
    is($decode->($ref->(0x44, 3, 6, 0) . $int->(2) . $op{'*'}, 3, 5), '$G$4*2', 'absolute reference, integer, value class');
    is($decode->($ref->(0x64, 3, 6, 0x4000) . "\x13", 3, 5), '-G$4', 'array class, unary minus');
    is($decode->($ref->(0x24, 3, 0) . $ref->(0x24, 3, 1) . $op{'-'} . $ref->(0x24, 3, 2) . $op{'-'}, 3, 5), 'A4-B4-C4',
        'left-associative chain without parentheses');
    is($decode->($ref->(0x24, 3, 0) . $ref->(0x24, 3, 1) . $ref->(0x24, 3, 2) . $op{'-'} . $op{'-'}, 3, 5), 'A4-(B4-C4)',
        'parentheses that precedence needs are added');
    is($decode->($ref->(0x24, 3, 0) . $ref->(0x24, 3, 1) . $op{'+'} . "\x15" . $int->(2) . $op{'*'}, 3, 5), '(A4+B4)*2',
        'ptgParen');
    is($decode->($int->(1) . "\x12", 3, 5), '+1', 'unary plus');
    is($decode->(pack('CCv', 0x19, 0x40, 0x0001) . $int->(7), 3, 5), '7', 'attribute: space');
    is($decode->($ref->(0x24, 3, 6) . $int->(100) . $op{'*'} . $int->(0) . pack('Cv', 0x41, 27) . $int->(100) . $op{'/'}, 3, 5),
        'ROUND(G4*100,0)/100', 'ROUND as ptgFunc, as Spreadsheet::WriteExcel writes it');
    is($decode->($ref->(0x24, 3, 6) . $int->(0) . pack('CCv', 0x22, 2, 27), 3, 5), 'ROUND(G4,0)', 'ROUND as ptgFuncVar');
    is($decode->($ref->(0x24, 3, 6) . pack('Cv', 0x41, 4), 3, 5), undef, 'other functions are not decoded');
    is($decode->($num->(1e-20), 3, 5), undef, 'a number without plain decimal form is not decoded');
    is($decode->(pack('Cvv', 0x25, 0, 0) . pack('vv', 1, 2), 3, 5), undef, 'ranges are not decoded');
    is($decode->($ref->(0x24, 3, 6) . $op{'/'}, 3, 5), undef, 'missing operand');
    is($decode->($ref->(0x24, 3, 6) . $int->(1), 3, 5), undef, 'two results');
    is($decode->(substr($num->(1.2), 0, 5), 3, 5), undef, 'truncated token');
    is($decode->('', 3, 5), undef, 'no tokens');

    my $shared = {'3,5' => [3, 5, 5, 5, pack('Cvv', 0x4C, 0, 1 | 0xC000) . $num->(1.2) . $op{'/'}]};
    is($decode->(pack('Cvv', 0x01, 3, 5), 4, 5, $shared), 'G5/1.2', 'shared formula: relative reference in the next row');
    is($decode->(pack('Cvv', 0x01, 3, 5), 3, 5, $shared), 'G4/1.2', 'shared formula: its first cell');
    is($decode->(pack('Cvv', 0x01, 3, 5), 6, 5, $shared), undef, 'shared formula outside its range');
    is($decode->(pack('Cvv', 0x01, 3, 6), 4, 5, $shared), undef, 'ptgExp to an array or table formula');
    my $back = {'3,5' => [3, 5, 5, 5, pack('Cvv', 0x4C, 0xFFFF, 0xFF | 0xC000)]};
    is($decode->(pack('Cvv', 0x01, 3, 5), 4, 5, $back), 'E4', 'shared formula: negative row and column offsets');
    my $ge = {'3,5' => [3, 5, 5, 5, $ref->(0x24, 3, 6) . $ref->(0x24, 3, 7) . "\x0C" . pack('vv', 0, 0) . $op{'+'} . $op{'+'}]};
    is($decode->(pack('Cvv', 0x01, 3, 5), 3, 5, $ge), undef, 'operator tokens below 0x20 are not read as references (ptgGE)');
}

{
    my $pricelist = 't/fixtures/20_roundtrip/pricelist.xls';    # 38 cells, 2 shared formulas, 5 COLINFO, 31 characters of formulas
    is(failure(sub {xls($pricelist, max_cells => 44)->read_sheets}), 'more than 44 cells',
        'shared formulas and column widths count as cells');
    is(failure(sub {xls($pricelist, max_formula => 5)->read_sheets}), 'formula longer than 5 characters in cell F4',
        'decoded formulas are bounded');
    is(failure(sub {xls($pricelist, max_text => 290)->read_sheets}), 'more than 290 characters of text and formulas',
        'decoded formulas count as text');
}

# Many cells sharing one long shared formula that is not decodable at its
# last token: the shared formula is decoded once per worksheet, not per cell.
{
    require Spreadsheet::WriteExcel;
    require OLE::Storage_Lite;
    my $cells = 5000;
    my $book  = Spreadsheet::WriteExcel->new("$dir/costly.tmp");
    my $sheet = $book->add_worksheet('S');
    $sheet->write_string(0, 0, 'h');
    $sheet->write_formula($_, 1, '=A1', 0) for 1 .. $cells;
    $sheet->write_formula(0, 25, '=' . join('+', ('A1') x 1360), 0);
    $book->close;
    my $root = OLE::Storage_Lite->new("$dir/costly.tmp")->getPpsTree(1);
    my ($stream) = grep {OLE::Storage_Lite::Ucs2Asc($_->{Name}) eq 'Workbook'} @{$root->{Child}};
    my $data = $stream->{Data};
    for (my $pos = 0; $pos + 4 <= length $data;) {
        my ($type, $length) = unpack 'vv', substr($data, $pos, 4);
        if ($type == 0x0006 && unpack('v', substr($data, $pos + 24, 2)) == 5) {    # =A1 becomes ptgExp to A1
            substr($data, $pos + 26, 5) = pack 'Cvv', 0x01, 0, 0;
        }
        elsif ($type == 0x0006) {    # the long formula becomes SHRFMLA over the grid, ending in ptgArea
            my $size   = $length - 10;
            my $tokens = pack 'Cvv', 0x2C, 0, 0xC000;
            $tokens .= pack('Cvv', 0x2C, 0, 0xC001) . "\x03" while length($tokens) + 6 + 1 <= $size;
            $tokens .= "\x25" x ($size - length $tokens);
            substr($data, $pos, 4 + $length) = pack('vv', 0x04BC, $length) . pack('vvCCCCv', 0, 65535, 0, 255, 0, 0, $size) . $tokens;
        }
        $pos += 4 + $length;
    }
    OLE::Storage_Lite::PPS::Root->new(undef, undef, [OLE::Storage_Lite::PPS::File->new(OLE::Storage_Lite::Asc2Ucs('Workbook'), $data)])
        ->save("$dir/costly.xls");
    my $start = time;
    my ($read) = @{xls("$dir/costly.xls")->read_sheets};
    cmp_ok(time - $start, '<', 5, "$cells cells sharing an undecodable shared formula, in time linear in the file");
    is($read->get(1, 1)->{formula}, undef, 'the undecodable shared formula keeps the cached values');

    # Structural: a decoded shared formula is kept per worksheet and
    # rendered for each cell.
    my $shared = {'3,5' => [3, 5, 5, 5, pack('Cvv', 0x4C, 0, 1 | 0xC000) . pack('Cd<', 0x1F, 1.2) . "\x06"]};
    my %decoded;
    my $decode = sub {Spreadsheet::JSSS::Format::XLS::_formula(pack('Cvv', 0x01, 3, 5), $_[0], 5, $shared, \%decoded)};
    is($decode->(3), 'G4/1.2', 'first cell decodes the shared formula');
    $shared->{'3,5'}[4] = "\x25";    # not read again
    is($decode->(4), 'G5/1.2', 'the next cell reuses the decoded shared formula');
}

# Column widths in the unit of the file: COLINFO and STANDARDWIDTH / 256.
{
    my ($sheet) = @{xls('t/fixtures/20_roundtrip/pricelist.xls')->read_sheets};
    is($sheet->widths(257)->[256], undef, 'COLINFO E:IW ends at the last XLS column');
    my ($plain) = @{xls($types)->read_sheets};
    is_deeply($plain->widths(2), [undef, undef], 'no width without COLINFO or STANDARDWIDTH');
}

# Exported widths are stored as the nearest whole pixel of a 7-pixel digit
# with 5 pixels of padding, narrow columns included; files keep 1/256 units.
{
    for my $width (0.3, 1, 1.7, 9.4, 11.5, 22.3, 254.9) {    # 9.4: 66 pixels, (66 - 5) / 7 * 7 < 61
        my $sheet = Spreadsheet::JSSS::Convert::Sheet->new(name => 'W', file => 'w.jsss');
        $sheet->set(0, 0, kind => 'number', value => 1);
        $sheet->add_widths(0, 0, $width);
        my $file = "$dir/width.xls";
        Spreadsheet::JSSS::Format::XLS->new(path => $file)->write_sheets([$sheet], $file);
        my ($back) = @{Spreadsheet::JSSS::Format::XLS->new(path => $file)->read_sheets};
        my $pixels = int($width * 7 + 0.5);
        cmp_ok(abs($back->widths(1)->[0] * 7 - $pixels), '<', 0.05, "width $width written as $pixels pixels");
    }
}

done_testing;
