use strict;
use warnings;
use utf8;
use Test::More;
use Spreadsheet::JSSS::Pattern;

my @warnings;
$SIG{__WARN__} = sub {push @warnings, @_};

sub compiled {
    my ($pattern) = @_;
    my ($regex, $error) = Spreadsheet::JSSS::Pattern->compile($pattern);
    die "$pattern: $error" if defined $error;
    return $regex;
}

my @valid = (
    # pattern, value, expected match
    ['^[A-Z]{3}-[0-9]{4}$', 'BAT-0001',     1],
    ['^[A-Z]{3}-[0-9]{4}$', 'BAT-0001x',    0],
    ['abc',                 'xxabcxx',      1, 'matches anywhere'],
    ['^a$',                 "a\n",          0, '$ does not match before a final line break'],
    ['^a$',                 'a',            1],
    ['^.$',                 "\x{2028}",     0, '. does not match U+2028'],
    ['^.$',                 "\r",           0, '. does not match CR'],
    ['^.$',                 'é',            1, '. matches a non-ASCII character'],
    ['^\d$',                '٣',            0, '\d is ASCII only'],
    ['^\w+$',               'abc_09',       1],
    ['^\w$',                'é',            0, '\w is ASCII only'],
    ['^\W$',                'é',            1],
    ['^\D$',                'x',            1],
    ['^[ \t]+$',            " \t",          1, 'tab escape in a class'],
    ['^a\nb$',              "a\nb",         1, 'LF escape'],
    ['^[^\d]$',             'x',            1, 'negated class with \d'],
    ['^[\D]$',              '5',            0, '\D inside a class'],
    ['^(?:ab|cd)+$',        'abcd',         1, 'non-capturing group and alternation'],
    ['^(ab){2,}$',          'ababab',       1],
    ['^a{2,3}$',            'aaaa',         0],
    ['^a{0,1000}$',         'a' x 1000,     1, 'counts up to 1000'],
    ['^([A-Z]{2}-)?[0-9]+$', 'AT-1',        1, 'optional group with a quantifier'],
    ['^(ab)+$',             'abab',         1, 'repeated group without a quantifier'],
    ['^\$\.\+\{\}\/$',      '$.+{}/',       1, 'escaped syntax characters'],
    ['^[\]\[\^\-\\\\]+$',   '][^-\\',       1, 'escaped class characters'],
    ['^[a-c]$',             'b',            1],
    ['^[\t-\r]$',           "\x0B",         1, 'range between escapes'],
    ['^A$',                 'a',            0, 'case-sensitive'],
    ['^.$',                 "\x{1F600}",    1, '. matches a character outside the BMP'],
    ['^[^a]$',              "\x{1F600}",    1, 'negated class matches a character outside the BMP'],
    ['^()*x$',              'x',            1, 'empty repeated group'],
    ['^(a|a)*$',            'a' x 30 . 'b', 0, 'alternation in a repeated group'],
);

is(ref compiled('a'), 're::engine::RE2', 'linear-time engine');
for my $case (@valid) {
    my ($pattern, $value, $expected, $name) = @$case;
    my $regex = compiled($pattern);
    $name //= "$pattern on '$value'";
    is(Spreadsheet::JSSS::Pattern->match($regex, $value) ? 1 : 0, $expected, $name);
    my $bytes = $value;
    next unless utf8::downgrade($bytes, 1) && $value =~ /[\x80-\xFF]/;
    is(Spreadsheet::JSSS::Pattern->match($regex, $bytes) ? 1 : 0, $expected, "$name: value stored as Latin-1");
}

my @invalid = (
    ['a*?',     'lazy quantifier'],
    ['a{3,1}',  'quantifier minimum greater than maximum'],
    ['a{1001}', 'count above 1000'],
    ['a{0,1001}', 'maximum above 1000'],
    ['a{2147483648,}', 'count beyond the Perl limit'],
    ['(a{1,10}){1,10}', 'counted quantifier inside a counted group'],
    ['(?:x|a?)*', 'optional atom inside a repeated group'],
    ['((ab)?c)+', 'quantifier in a nested group inside a repeated group'],
    ['[a-]',    'unescaped - at the end of a class'],
    ['[a[b]',   'unescaped [ in a class'],
    ['[\d-z]',  'range starting with a class escape'],
    ['[z-a]',   'range out of order'],
    ['[]',      'empty class'],
    ['a{',      'unescaped {'],
    ['a}',      'unescaped }'],
    ['\s',      '\s is not in the subset'],
    ['\b',      'word boundary is not in the subset'],
    ['(?=a)',   'lookahead'],
    ['(?{ 1 })', 'Perl code block'],
    ['(a',      'missing )'],
    ['a)',      'unmatched )'],
    ['*a',      'quantifier without atom'],
    ['^*',      'quantifier after an anchor'],
    ['a/b',     'unescaped /'],
    ['a\\',     'trailing backslash'],
    ['[^]',     'empty negated class'],
    ['[a',      'missing ]'],
);
my (undef, $escape_error) = Spreadsheet::JSSS::Pattern->compile("a\\\n");
is($escape_error, 'unsupported escape "\\\\\\n" at position 2', 'escape quoted in the message');
my ($large, $large_error) = Spreadsheet::JSSS::Pattern->compile('a{1000}' x 1000);
ok(!defined $large, 'pattern beyond the engine limit rejected');
is($large_error, 'pattern too large', 'with a message');

my $nested = sub {'(' x $_[0] . 'a' . ')' x $_[0]};
my ($deepest, $deepest_error) = Spreadsheet::JSSS::Pattern->compile($nested->(50));
is($deepest_error, undef, 'groups nested 50 deep');
my (undef, $deep_error) = Spreadsheet::JSSS::Pattern->compile($nested->(51));
is($deep_error, 'groups nested deeper than 50 at position 51', 'nesting limit in the message');

for my $case (@invalid) {
    my ($pattern, $name) = @$case;
    my ($regex, $error) = Spreadsheet::JSSS::Pattern->compile($pattern);
    ok(!defined $regex && defined $error, "$name: $pattern rejected") or diag "accepted as $regex";
    like($error // '', qr/at position \d+\z/, "$name: error has a position");
}

is_deeply(\@warnings, [], 'no warnings');

done_testing;
