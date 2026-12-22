use strict;
use warnings;
use Test::More;
use Spreadsheet::JSSS::Column;
use Spreadsheet::JSSS::Formula;
use Spreadsheet::JSSS::JSON;

sub formula {Spreadsheet::JSSS::Formula->new(expression => $_[0], @_[1 .. $#_])}

subtest 'grammar' => sub {
    for my $text ('price*quantity', 'net+net*vat_permille/1000', '--a', '-a*b', '(a)', " a  +\tb ", '007+a', 'a_1-_b') {
        is(formula($text)->error, undef, "'$text' is valid");
    }
    for my $text ('', ' ', 'a+', '+a', 'a b', '1a', 'a.b', 'A', 'price*0.15', 'sum(a)', 'B2', 'system(1)',
        'a++b', '(a', 'a)', '()', 'a*/b', 'a=1', "a\nb", 'a+-')
    {
        like(formula($text)->error // '', qr/syntax error/, "'$text' is a syntax error");
    }
    like(formula('9007199254740992')->error, qr/literal 9007199254740992 is outside the integer range/,
        'literal above 2^53-1');
    is(formula('9007199254740991-a')->error, undef, 'literal at 2^53-1');
};

subtest 'parser resources' => sub {
    my @warnings;
    local $SIG{__WARN__} = sub {push @warnings, @_};
    my $deep = formula(('(' x 300) . 'a' . (')' x 300));
    is($deep->error, undef, '300 nested parentheses parse');
    is($deep->evaluate({a => 7}), 7, 'and evaluate');
    is_deeply(\@warnings, [], 'without warnings');

    my $real  = \&Spreadsheet::JSSS::Formula::_tokens;
    my $calls = 0;
    no warnings 'redefine';
    local *Spreadsheet::JSSS::Formula::_tokens = sub {$calls++; goto &$real};
    my $formula = formula('a+(b*c)');
    is($formula->error, undef, 'formula parses');
    is_deeply([$formula->references], [qw(a b c)], 'references');
    is($calls, 1, 'parsed once');
};

subtest 'references' => sub {
    is_deeply([formula('net+net*vat/1000-net')->references], ['net', 'vat'], 'unique names in order');
    is_deeply([formula('1+2')->references], [], 'no names');

    my @columns = map {Spreadsheet::JSSS::Column->new(index => $_->[0], definition => $_->[1])} (
        [0, {name => 'price', type => 'integer'}],
        [1, {name => 'ratio', type => 'number'}],
        [2, {name => 'seen',  type => 'timestamp'}],
        [3, {name => 'label', type => 'string'}],
    );
    is(formula('price*ratio+seen', columns => \@columns)->error, undef, 'numeric columns');
    like(formula('price*nett', columns => \@columns)->error, qr/unknown column 'nett'/, 'unknown column');
    like(formula('price+label', columns => \@columns)->error, qr/column 'label' of type string/, 'string operand');
};

subtest 'evaluation order and precedence' => sub {
    is(formula('a-b-c')->evaluate({a => 10, b => 3, c => 2}), 5,  'left associative minus');
    is(formula('a/b*c')->evaluate({a => 10, b => 4, c => 2}), 5,  '(a/b)*c, not a/(b*c)');
    is(formula('a/(b*c)')->evaluate({a => 10, b => 4, c => 2}), 1, 'parentheses');
    is(formula('-a*b')->evaluate({a => 3, b => 4}), -12, 'unary minus');
    is(formula('--a')->evaluate({a => 5}), 5, 'repeated unary minus');
    is(formula('a+b')->evaluate({a => undef, b => 2}), 2, 'null operand counts as 0');
    is(formula('a*100')->evaluate({a => 0.29}), 29, 'number operand, rounded once at the end');
    is(formula('net+net*vat/1000')->evaluate({net => 25998, vat => 200}), 31198, 'spec example');
};

subtest 'rounding' => sub {
    is(formula('5/2')->evaluate({}), 3, '2.5 rounds to 3');
    is(formula('-5/2')->evaluate({}), -3, '-2.5 rounds to -3');
    is(formula('49999/20000')->evaluate({}), 2, '2.49995 rounds to 2');
    my $zero = formula('0*-2')->evaluate({});
    is(sprintf('%g', $zero), '0', '-0 is returned as 0');
    is(sprintf('%g', formula('-1/4')->evaluate({})), '0', '-0.25 rounds to 0, not -0');
    is(Spreadsheet::JSSS::Formula::round_half_away(2.4999), 2,  'function: 2.4999');
};

sub dies_like {
    my ($text, $values, $pattern, $name) = @_;
    my $ok    = eval {formula($text)->evaluate($values); 1};
    my $error = $@;
    ok(!$ok, "$name dies");
    like($error, $pattern, "$name message");
}

subtest 'evaluation errors' => sub {
    my $max = 9007199254740991;
    dies_like('a/b',     {a => 1,    b => 0}, qr/division by zero/, 'division by zero');
    dies_like('a*b',     {a => $max, b => 2}, qr/out of range/,     'result above 2^53-1');
    dies_like('(a+a)-a', {a => $max},         qr/out of range/,     'intermediate result above 2^53-1');
    dies_like('a+1',     {a => 1e300},        qr/out of range/,     'operand above 2^53-1');
    dies_like('a+1',     {a => 9**9**9},      qr/out of range|finite/, 'infinite operand');
    dies_like('a+',      {a => 1},            qr/syntax error/,     'invalid formula');
};

done_testing;
