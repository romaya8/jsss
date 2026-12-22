use strict;
use warnings;
use Test::More;
use Spreadsheet::JSSS::Convert::Formula;

my $F = 'Spreadsheet::JSSS::Convert::Formula';

# Import: A1 formulas of one row; columns are 0-based, rows 1-based as in A1.
my %names  = (1 => 'price', 2 => 'quantity', 3 => 'total', 4 => 'rate');
my %scales = (1 => 100, 2 => 1, 3 => 100, 4 => 10000);

for my $case (
    ['B2*C2',        2, 'price*quantity',           'scales cancel in a product'],
    ['$B5*C$5',      5, 'price*quantity',           'absolute markers on the same row'],
    ['B2*C2*(1+E2)', 2, 'price*quantity*(1+rate/10000)', 'scaled references in a sum'],
    ['C2*2.5',       2, 'quantity*250',             'decimal literal folded into the factor'],
    ['-B2 - C2/4',   2, '(-price/100-quantity/4)*100', 'unary minus and division'],
    ['(C2)',         2, 'quantity*100',             'parentheses around a single term'],
    ['+C2',          2, 'quantity*100',             'unary plus dropped'],
    ['C2-(C2-C2)',   2, '(quantity-(quantity-quantity))*100', 'right operand keeps its parentheses'],
    )
{
    my ($a1, $row, $jsss, $name) = @$case;
    my $formula = $F->parse_a1($a1, $row);
    ok($formula, "$name: parsed") or next;
    is($formula->to_jsss(names => \%names, scales => \%scales, result_scale => 100), $jsss, $name);
}

is($F->parse_a1('B2*C2', 2)->key, $F->parse_a1('$B3*C3', 3)->key, 'same formula relative to the row');
isnt($F->parse_a1('B2*C2', 2)->key, $F->parse_a1('C2*B2', 2)->key, 'operand order matters');
is_deeply([$F->parse_a1('B2*C2+B2', 2)->columns], [1, 2], 'referenced columns');

for my $case (
    ['SUM(B2:C2)', 2, 'function'],
    ['B2:C2',      2, 'range'],
    ['B3*C2',      2, 'reference to another row'],
    ['Other!B2',   2, 'reference to another worksheet'],
    ['B2^2',       2, 'power'],
    ['B2&"x"',     2, 'text operator'],
    ['B2>1',       2, 'comparison'],
    ['5%',         2, 'percent literal'],
    ['1E3',        2, 'exponent literal'],
    ['B2*',        2, 'incomplete'],
    ['9007199254740992', 2, 'literal outside the integer range'],
    )
{
    my ($a1, $row, $name) = @$case;
    ok(!defined $F->parse_a1($a1, $row), "$name rejected: $a1");
}

ok(!defined $F->parse_a1('(' x 65 . 'C2' . ')' x 65, 2), 'parentheses nested more than 64 levels rejected');
ok(!defined $F->parse_a1('-' x 65 . 'C2', 2), 'signs nested more than 64 levels rejected');
ok(defined $F->parse_a1('(' x 63 . '-C2' . ')' x 63, 2), '64 levels of parentheses and signs accepted');
ok(!defined $F->parse_a1('C2+' x 3000 . 'C2', 2), 'longer than 8192 characters rejected');
{
    my @warnings;
    local $SIG{__WARN__} = sub {push @warnings, @_};
    my $chain = $F->parse_a1('C2+' x 2700 . 'C2', 2);
    ok($chain && $chain->to_jsss(names => \%names, scales => \%scales, result_scale => 1) && $chain->key,
        'a long operator chain within 8192 characters');
    is_deeply(\@warnings, [], 'without deep recursion warnings');
}

# Export: JSSS formula to A1 for one row, on human values.
my %letters = (price => 'B', quantity => 'C', total => 'D', rate => 'E', count => 'F');
my %human   = (price => 100, quantity => 1, total => 100, rate => 10000, count => 1);
for my $case (
    ['price*quantity',          100, 'ROUND(B7*100*C7,0)/100', 'scaled operands and result'],
    ['count*quantity',          1,   'F7*C7',                  'integers without division need no ROUND'],
    ['count*2-quantity',        1,   'F7*2-C7',                'literals'],
    ['quantity/2',              1,   'ROUND(C7/2,0)',          'division needs ROUND'],
    ['-(count-quantity)*count', 1,   '-(F7-C7)*F7',            'unary minus and parentheses'],
    )
{
    my ($jsss, $scale, $a1, $name) = @$case;
    my $text = $F->to_a1($jsss, row => 7, letters => \%letters, scales => \%human, result_scale => $scale,
        integers => {count => 1, quantity => 1});
    is($text, $a1, $name);
}

is($F->to_a1('(' x 70 . 'count' . ')' x 70, row => 7, letters => \%letters, scales => \%human, result_scale => 1,
        integers => {count => 1}), 'F7', 'export accepts any nesting the specification allows');

is(Spreadsheet::JSSS::Convert::Formula->shift_a1(q{A2*$B$1+B$1+$C2+SUM(C2:C3)+LOG10(2)&"A1"}, 2, 1),
    q{B4*$B$1+C$1+$C4+SUM(D4:D5)+LOG10(2)&"A1"},
    'shift_a1 moves relative references only, not function names or text');

# The shapes export writes: ROUND(EXPR,0)/S and ROUND(EXPR,0).
{
    my $F = 'Spreadsheet::JSSS::Convert::Formula';
    my %g = (names => {5 => 'net', 6 => 'gross'}, scales => {5 => 100, 6 => 100});
    my $round = $F->parse_a1('ROUND(G4*100*5/6,0)/100', 4);
    is($round && $round->to_jsss(%g, result_scale => 100), 'gross*5/6', 'ROUND(EXPR,0)/S with S the result scale');
    is($round && $round->to_jsss(%g, result_scale => 1000), undef, 'S differs from the result scale');
    my $plain = $F->parse_a1('ROUND(B2*C2,0)', 2);
    is($plain && $plain->to_jsss(names => {1 => 'b', 2 => 'c'}, scales => {}), 'b*c', 'ROUND(EXPR,0) without scale');
    is($plain && $plain->to_jsss(names => {1 => 'b', 2 => 'c'}, scales => {}, result_scale => 100), undef,
        'ROUND(EXPR,0) for a scaled result');
    isnt($round && $round->key, $F->parse_a1('G4*100*5/6', 4)->key, 'ROUND is part of the key');
    is_deeply([$round ? $round->columns : ()], [6], 'columns inside ROUND');
    is($F->parse_a1('ROUND(G4,2)', 4), undef, 'other digits');
    is($F->parse_a1('ROUND(G4,0)/100+1', 4), undef, 'ROUND inside an expression');
    is($F->parse_a1('ROUND(G4,0)+ROUND(H4,0)', 4), undef, 'two ROUNDs');
    is($F->parse_a1('ROUND(ROUND(G4,0),0)', 4), undef, 'nested ROUND');
    is($F->parse_a1('ROUND(G4,0)/3', 4), undef, 'divisor that is no power of ten');
}

done_testing;
