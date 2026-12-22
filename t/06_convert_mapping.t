use strict;
use warnings;
use utf8;
use Test::More;
use File::Temp qw(tempdir);
use JSON::PP;
use Path::Tiny qw(path);
use Spreadsheet::JSSS;
use Spreadsheet::JSSS::Convert::Export;
use Spreadsheet::JSSS::Convert::Import;
use Spreadsheet::JSSS::Convert::Decimal;
use Spreadsheet::JSSS::Convert::Sheet;

# Convert::Import and Convert::Export on in-memory sheets, so the mapping
# rules of docs/jsss/conversion.md are tested without any file format.

my $json = JSON::PP->new->utf8;

sub sheet {
    my ($name, @rows) = @_;
    my $sheet = Spreadsheet::JSSS::Convert::Sheet->new(name => $name, file => 'in.xlsx');
    for my $r (0 .. $#rows) {
        for my $c (0 .. $#{$rows[$r]}) {
            my $cell = $rows[$r][$c] // next;
            $sheet->set($r, $c, ref $cell ? %$cell : (kind => 'string', value => $cell));
        }
    }
    return $sheet;
}

sub num {
    my ($value, %facts) = @_;
    return {kind => 'number', value => $value, %facts};
}

# Imports the sheets; returns the decoded lines per worksheet name, the
# losses as strings, and the validation diagnostics.
sub import_sheets {
    my (@sheets) = @_;
    my $dir    = path(tempdir(CLEANUP => 1))->child('out.jsss');
    my $import = Spreadsheet::JSSS::Convert::Import->new(sheets => \@sheets, file => 'in.xlsx');
    $import->write("$dir");
    my $index = $json->decode($dir->child('index.json')->slurp_raw);
    my %lines;
    for my $entry (@{$index->{worksheets}}) {
        $lines{$entry->{name}} = [map {$json->decode($_)} $dir->child($entry->{file})->lines_raw];
    }
    my @losses = map {$_->as_string} map {@{$_->losses}} @sheets;
    push @losses, map {$_->as_string} @{$import->losses};
    my @errors = map {$_->as_string} grep {$_->is_error} @{Spreadsheet::JSSS->validate("$dir")};
    return (\%lines, \@losses, \@errors, $index);
}

# The type mapping as a whole is tested by t/fixtures/17_xlsx/types.
my ($lines, $losses, $errors) = import_sheets(sheet('S', ['Price'], [num('19.99', decimals => 2, currency => 'EUR', code => '#,##0.00 [$€-407]')]));
is_deeply($lines->{S}[0][0], {heading => 1, name => 'price', title => 'Price', type => 'integer', scale => 100, unit => 'EUR',
    display => '#,##0.00 [$€-407]'}, 'currency from facts, whatever the source dialect');

($lines, $losses) = import_sheets(sheet('S',
    ['Unit Price', 'Unit-Price', '2nd', 'Cost', 'Big'],
    [num('1.5', decimals => 1), num('1', code => '"$"0', symbol => '$'), num('1'), num('1.5'), num('100000000000000000')],
    [num('1.25', decimals => 1), num('2', code => '"$"0', symbol => '$'), num('2'), num('2.25'), num('3')],
));
is_deeply([map {$_->{name}} @{$lines->{S}[0]}], ['unit_price', 'unit_price_2', '_2nd', 'cost', 'big'], 'derived names');
is_deeply([map {$_->{type}} @{$lines->{S}[0]}], ['number', 'integer', 'integer', 'number', 'string'], 'fallback types');
is_deeply($lines->{S}[2], [1.25, 2, 2, 2.25, '3'], 'numbers kept, out-of-range column as strings');
is_deeply($losses, [
    'in.xlsx:S:A: warning: no fixed scale fits, imported as number',
    'in.xlsx:S:B: warning: currency $ not recognized, no unit set',
    'in.xlsx:S:D: warning: no fixed scale fits, imported as number',
    'in.xlsx:S:E: warning: integer outside ±(2^53−1), imported as string',
], 'number losses');

($lines, $losses) = import_sheets(sheet('S', ['Mixed', 'B'], ['x', 'y'], [num('1'), 'z']));
is_deeply($lines->{S}, [['Mixed', 'B'], ['x', 'y'], [1, 'z']], 'type conflict: headerless');
is_deeply($losses, ['in.xlsx:S:A: warning: types string and number conflict, worksheet imported headerless'], 'conflict reported');

($lines, $losses) = import_sheets(sheet('S', [num('1'), 'a'], [num('2'), 'b']));
is_deeply($lines->{S}, [[1, 'a'], [2, 'b']], 'first row with a number: headerless');
is_deeply($losses, [], 'headerless is no loss');

($lines, $losses, $errors) = import_sheets(sheet('S',
    ['A', 'B', 'Sum', 'Odd', 'Err'],
    [num('1'), num('2'), num('3', formula => 'A2+B2'), num('4', formula => 'A2+B2'), {kind => 'error', value => '#DIV/0!'}],
    [num('5'), num('6'), num('11', formula => 'A3+B3'), num('10', formula => 'SUM(A3:B3)'), num('1')],
    [num('7'), num('8'), num('14', formula => 'A4+B4-1'), num('16', formula => 'A4+B4'), num('2')],
));
is_deeply($lines->{S}[0][2]{formula}, 'a+b', 'column formula of the most frequent formula');
is_deeply($lines->{S}[3][2], {formula => 'a+b-1', value => 14}, 'deviating formula as override');
ok(!exists $lines->{S}[0][3]{formula}, 'no column formula when a cell has an unsupported formula');
is_deeply([map {$_->[3]} @{$lines->{S}}[1 .. 3]], [4, 10, 16], 'values kept');
is($lines->{S}[1][4], undef, 'error value imported as null');
is_deeply($losses, [
    'in.xlsx:S:C4: warning: formula A4+B4-1 kept as override',
    'in.xlsx:S:D: warning: formula A2+B2 does not reproduce the cached values, values kept',
    'in.xlsx:S:D3: warning: formula SUM(A3:B3) not supported, value kept',
    'in.xlsx:S:E2: warning: error value #DIV/0! imported as null',
], 'formula and error losses');
is_deeply($errors, [], 'override workbook validates');

($lines, $losses) = import_sheets(sheet('S', ['A', 'B'], [num('1'), num('5', formula => 'A2*2')], [num('2'), num('4', formula => 'A3*2')]));
ok(!exists $lines->{S}[0][1]{formula}, 'a formula that misses a cached value is not kept');
is_deeply($losses, ['in.xlsx:S:B: warning: formula A2*2 does not reproduce the cached values, values kept'],
    'reproduction failure reported');

# Export of a workbook with title rows, fixed point, a formula, an override,
# formulas on a timestamp column and metadata without a spreadsheet
# equivalent.
my $book = path(tempdir(CLEANUP => 1))->child('book.jsss');
$book->mkpath;
$book->child('index.json')->spew_raw(qq({"format":"JSSS","version":"0.1","title":"T","description":"D","x-owner":"o",)
    . qq("worksheets":[{"name":"Items","file":"items.jsonl","description":"d"}]}\n));
$book->child('README.md')->spew_raw("# Book\n");
$book->child('items.jsonl')->spew_utf8(join "\n",
    '[{"heading":2,"title":"Stock"}]',
    '[{"heading":1,"name":"price","type":"integer","scale":100,"display":"0.00","description":"net"},'
        . '{"name":"qty","type":"integer","title":"Quantity"},'
        . '{"name":"total","type":"integer","scale":100,"formula":"price*qty"},'
        . '{"name":"at","type":"timestamp","x-note":"n"},{"name":"day","type":"date"},{"name":"ok","type":"boolean"},'
        . '{"name":"age","type":"integer","formula":"at/86400"}]',
    '[1999,3,5997,1796650805,"2026-12-07",true,20795]',
    '[150,2,{"formula":"price*qty-100","value":200},null,null,false,{"formula":"qty+at/3600","value":5}]', '');
my $export = Spreadsheet::JSSS::Convert::Export->new(workbook => Spreadsheet::JSSS->open("$book"), file => 'book.jsss');
my ($items) = @{$export->sheets};
is($items->name, 'Items', 'worksheet name');
my %got = map {my ($r, $c) = split /,/; (Spreadsheet::JSSS::Convert::Sheet->address($r, $c) => $items->cells->{$_})}
    keys %{$items->cells};
is_deeply(\%got, {
    A1 => {kind => 'string', value => 'Stock'},
    A2 => {kind => 'string', value => 'price'},
    B2 => {kind => 'string', value => 'Quantity'},
    C2 => {kind => 'string', value => 'total'},
    D2 => {kind => 'string', value => 'at'},
    E2 => {kind => 'string', value => 'day'},
    F2 => {kind => 'string', value => 'ok'},
    G2 => {kind => 'string', value => 'age'},
    G3 => {kind => 'number', value => '20795'},
    G4 => {kind => 'number', value => '5'},
    A3 => {kind => 'number', value => '19.99', code => '0.00'},
    B3 => {kind => 'number', value => '3'},
    C3 => {kind => 'number', value => '59.97', code => '0.00', formula => 'ROUND(A3*100*B3,0)/100'},
    D3 => {kind => 'datetime', value => '2026-12-07T13:40:05', code => 'yyyy-mm-dd hh:mm:ss'},
    E3 => {kind => 'date', value => '2026-12-07', code => 'yyyy-mm-dd'},
    F3 => {kind => 'boolean', value => 1},
    A4 => {kind => 'number', value => '1.5', code => '0.00'},
    B4 => {kind => 'number', value => '2'},
    C4 => {kind => 'number', value => '2', code => '0.00', formula => 'ROUND(A4*100*B4-100,0)/100'},
    F4 => {kind => 'boolean', value => 0},
}, 'exported cells');
is_deeply([map {$_->as_string} @{$export->losses}], [
    'book.jsss:Items:: warning: workbook title, description, x-owner not exported',
    'book.jsss:Items:: warning: worksheet description not exported',
    'book.jsss:Items:: warning: file README.md not exported',
    'book.jsss:Items:A: warning: column description not exported',
    'book.jsss:Items:B: warning: column name not exported',
    'book.jsss:Items:D: warning: column x-note not exported',
    'book.jsss:Items:D: warning: time zone UTC not stored',
    'book.jsss:Items:G: warning: formula at/86400 not exported, values kept',
    'book.jsss:Items:G4: warning: formula qty+at/3600 not exported, value kept',
], 'export losses');

# Worksheet files of long or repeated names: at most 64 characters before
# the number and suffix.
{
    my $long = 'Ä' . 'b' x 300;
    my (undef, undef, $errs, $idx) = import_sheets(sheet($long, ['x']), sheet("$long!", ['y']), sheet('!', ['z']));
    is_deeply([map {$_->{file}} @{$idx->{worksheets}}], ['b' x 64 . '.jsonl', 'b' x 64 . '_2.jsonl', 'sheet.jsonl'],
        'file names of long names are cut and numbered');
    is_deeply($errs, [], 'the workbook is valid');
}

# Duplicate names take the next free number, also one a title already has.
is_deeply([Spreadsheet::JSSS::Convert::Import->column_names('a', 'a 2', 'A', 'a?', 'a 2?', 'a!')],
    ['a', 'a_2', 'a_3', 'a_', 'a_2_', 'a__2'], 'numbered column names');
{
    my $start = time;
    my @names = Spreadsheet::JSSS::Convert::Import->column_names(('!') x 16_384);
    is($names[-1], '__16384', 'a full row of titles with the same name');
    cmp_ok(time - $start, '<', 2, 'is numbered in linear time');
}

# JSON text holds neither noncharacters nor surrogates.
for my $case (
    ['in.xlsx:S:: error: invalid character U+FDD0 in row 2', sheet('S', ['A'], ["x\x{FDD0}"])],
    ['in.xlsx:S:: error: invalid character U+D800 in row 1', sheet('S', ["A\x{D800}"], ['x'])],
    ['in.xlsx:S:: error: invalid character U+D83D in row 1', sheet('S', ['A'], [num('1', code => "0\x{D83D}")])],
    ['in.xlsx: error: invalid character U+FFFF in a worksheet name', sheet("S\x{FFFF}", ['A'])],
    )
{
    my ($expected, $sheet) = @$case;
    my @warnings;
    local $SIG{__WARN__} = sub {push @warnings, @_};
    is(eval {import_sheets($sheet); 1} ? undef : ref $@ ? $@->as_string : $@, $expected, $expected);
    is_deeply(\@warnings, [], 'without Perl warnings');
}

# Formulas longer than the target format holds are written as values.
my $long = path(tempdir(CLEANUP => 1))->child('long.jsss');
$long->mkpath;
$long->child('index.json')->spew_raw(qq({"format":"JSSS","version":"0.1","worksheets":[{"name":"L","file":"l.jsonl"}]}\n));
$long->child('l.jsonl')->spew_raw(join "\n",
    '[{"heading":1,"name":"a","type":"integer"},{"name":"b","type":"integer","formula":"a+a+a"}]',
    '[1,3]', '[2,{"formula":"a+a+a+a+a+a","value":12}]', '[3,9]', '');
my $short = Spreadsheet::JSSS::Convert::Export->new(workbook => Spreadsheet::JSSS->open("$long"), file => 'long.jsss', max_formula => 7);
my ($l) = @{$short->sheets};
is_deeply([map {$l->get($_, 1)->{formula}} 1 .. 3], [undef, undef, undef], 'no formula longer than the format holds');
is_deeply([map {$_->as_string} @{$short->losses}], [
    'long.jsss:L:B: warning: formula a+a+a not exported, values kept',
    'long.jsss:L:B3: warning: formula a+a+a+a+a+a not exported, value kept',
], 'long formulas reported');
my $fits = Spreadsheet::JSSS::Convert::Export->new(workbook => Spreadsheet::JSSS->open("$long"), file => 'long.jsss', max_formula => 8);
is_deeply([map {$fits->sheets->[0]->get($_, 1)->{formula}} 1 .. 3], ['A2+A2+A2', undef, 'A4+A4+A4'],
    'the column formula fits, the override does not');

like(eval {Spreadsheet::JSSS::Convert::Sheet->new(name => 'S', file => 'x')->set(-1, 0, kind => 'number', value => 1); 1} ? '' : $@,
    qr/\Ainvalid cell position -1,0/, 'a reader cannot place a cell before A1');

# Column widths: ranges in source order, the first covering range wins, the
# worksheet default fills the rest; only the requested columns are resolved.
{
    my $sheet = Spreadsheet::JSSS::Convert::Sheet->new(name => 'W', file => 'in.xlsx');
    is_deeply($sheet->widths(2), [undef, undef], 'no widths');
    $sheet->add_widths(1, 2, 20);
    $sheet->add_widths(0, 16383, 9);
    $sheet->add_widths(2, 2, 30);
    is_deeply($sheet->widths(4), [9, 20, 20, 9], 'first range wins');
    $sheet->default_width(8.5);
    $sheet->add_widths(5, 9, 7);
    is_deeply($sheet->widths(6), [9, 20, 20, 9, 9, 9], 'ranges before the default');
    my $gap = Spreadsheet::JSSS::Convert::Sheet->new(name => 'G', file => 'in.xlsx', default_width => 8.5);
    $gap->add_widths(1, 1, 20);
    is_deeply($gap->widths(3), [8.5, 20, 8.5], 'default for columns without a range');
}

# Rounding on the decimal digits, half away from zero.
{
    my $D = 'Spreadsheet::JSSS::Convert::Decimal';
    is($D->round_to_integer('16.666666666666668', 2), '1667', 'rounds up');
    is($D->round_to_integer('20.833333333333336', 2), '2083', 'rounds down');
    is($D->round_to_integer('26.85', 1), '269', 'half away from zero, on the digits');
    is($D->round_to_integer('-0.125', 2), '-13', 'negative half');
    is($D->round_to_integer('-0.001', 2), '0', 'no negative zero');
    is($D->round_to_integer('12.5', 2), '1250', 'exact values are shifted');
    is($D->round_to_integer('1e-20', 2), '0', 'exponent form');
    is($D->round_to_integer('9007199254740992', 0), undef, 'out of range');
}

done_testing;
