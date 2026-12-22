use strict;
use warnings;
use utf8;
use Test::More;
use JSON::PP ();
use Spreadsheet::JSSS::JSON;

my $JSON = 'Spreadsheet::JSSS::JSON';

subtest 'decode values' => sub {
    my $data = $JSON->decode('[1,-2.50,"a\\u00e9\\n",true,false,null,{"b":[]}]');
    is(ref $data, 'ARRAY', 'array');
    isa_ok($data->[0], 'Spreadsheet::JSSS::JSON::Number');
    is($data->[0]->text, '1',     'number keeps its text');
    is($data->[1]->text, '-2.50', 'fraction keeps its text');
    is($data->[1]->value, -2.5, 'number value');
    ok($data->[0]->is_integer && !$data->[1]->is_integer, 'integer form is read from the text');
    is($data->[2], "aé\n", 'string escapes');
    ok(JSON::PP::is_bool($data->[3]) && $data->[3], 'true');
    ok(JSON::PP::is_bool($data->[4]) && !$data->[4], 'false');
    ok(!defined $data->[5], 'null');
    is_deeply($data->[6], {b => []}, 'object');
    is(scalar @{$JSON->decode(" \t[ ]\r\n")}, 0, 'whitespace around tokens');
    is($JSON->decode('"\\ud83d\\ude00"'), "\x{1F600}", 'escaped surrogate pair');
    is($JSON->decode('"\\/"'), '/', 'escaped solidus');
};

subtest 'integer text' => sub {
    my %cases = (
        '5'                 => [1, 1],
        '5.0'               => [0, 1],
        '5e0'               => [0, 1],
        '-0'                => [0, 1],
        '0'                 => [1, 1],
        '9007199254740991'  => [1, 1],
        '-9007199254740991' => [1, 1],
        '9007199254740992'  => [1, 0],
        '9007199254740993'  => [1, 0],
        '-9007199254740993' => [1, 0],
    );
    for my $text (sort keys %cases) {
        my $number = $JSON->decode($text);
        is($number->is_integer ? 1 : 0, $cases{$text}[0], "$text integer form");
        is($number->in_integer_range ? 1 : 0, $cases{$text}[1], "$text in integer range")
            if $number->is_integer;
    }
};

sub rejects {
    my ($text, $pattern, $name) = @_;
    my $ok    = eval {$JSON->decode($text); 1};
    my $error = $@;
    ok(!$ok, "$name rejected");
    like($error, $pattern, "$name message");
    return $error;
}

subtest 'I-JSON rejections' => sub {
    rejects('{"a":1,"a":2}',   qr/duplicate member name "a"/, 'duplicate member');
    rejects('{"a\\nb":1,"a\\nb":2}', qr/duplicate member name "a\\nb"$/, 'duplicate member name quoted');
    rejects('"\\ud800"',       qr/surrogate/,                 'lone escaped surrogate');
    rejects('"\\udc00\\ud800"', qr/surrogate/,                'reversed surrogates');
    rejects("\"\x{D800}\"",    qr/surrogate/,                 'literal surrogate');
    rejects('"\\ufdd0"',       qr/noncharacter/,              'escaped noncharacter');
    rejects("\"\x{FFFF}\"",    qr/noncharacter/,              'literal noncharacter');
    rejects("\"\x{1FFFE}\"",   qr/noncharacter/,              'plane 1 noncharacter');
    rejects('{"\\uffff":1}',   qr/noncharacter/,              'noncharacter member name');
    rejects('1e400',           qr/out of range/,              'number beyond binary64');
    rejects('-1e400',          qr/out of range/,              'negative number beyond binary64');
};

subtest 'grammar errors with positions' => sub {
    rejects('01',      qr/at character 1\b/, 'leading zero');
    rejects('+1',      qr/at character 1\b/, 'plus sign');
    rejects('.5',      qr/at character 1\b/, 'leading dot');
    rejects('1.',      qr/at character 1\b/, 'trailing dot');
    rejects('-',       qr/at character 1\b/, 'lone minus');
    rejects('1e',      qr/at character 1\b/, 'empty exponent');
    rejects('NaN',     qr/at character 1\b/, 'NaN');
    unlike(rejects('[1,]', qr/at character 4\b/, 'trailing comma in array'), qr/ at \S+ line \d+/,
        'message has no Perl location');
    rejects('{"a":1,}', qr/at character 8\b/, 'trailing comma in object');
    rejects("\"a\tb\"", qr/at character 3\b/, 'raw control character');
    rejects('"\\x41"', qr/at character 2\b/, 'unknown escape');
    rejects('"\\U0041"', qr/at character 2\b/, 'uppercase u escape');
    rejects('"\\u00g1"', qr/at character 2\b/, 'bad hex digit');
    rejects('"abc',    qr/at character 1\b/, 'unterminated string');
    rejects('[1] [2]', qr/at character 5\b/, 'trailing data');
    rejects('[1 2]',   qr/at character 4\b/, 'missing comma');
    rejects('{1:2}',   qr/at character 2\b/, 'non-string member name');
    rejects('{"a" 1}', qr/at character 6\b/, 'missing colon');
    rejects('',        qr/at character 1\b/, 'empty text');
    rejects('tru',     qr/at character 1\b/, 'truncated literal');
    rejects('[' x 1000, qr/nesting/,         'deep nesting');
};

my @numbers = (
    # RFC 8785, appendix B
    ['0000000000000000', '0'],
    ['8000000000000000', '0'],
    ['0000000000000001', '5e-324'],
    ['8000000000000001', '-5e-324'],
    ['7fefffffffffffff', '1.7976931348623157e+308'],
    ['ffefffffffffffff', '-1.7976931348623157e+308'],
    ['4340000000000000', '9007199254740992'],
    ['c340000000000000', '-9007199254740992'],
    ['4430000000000000', '295147905179352830000'],
    ['44b52d02c7e14af5', '9.999999999999997e+22'],
    ['44b52d02c7e14af6', '1e+23'],
    ['44b52d02c7e14af7', '1.0000000000000001e+23'],
    ['444b1ae4d6e2ef4e', '999999999999999700000'],
    ['444b1ae4d6e2ef4f', '999999999999999900000'],
    ['444b1ae4d6e2ef50', '1e+21'],
    ['3eb0c6f7a0b5ed8c', '9.999999999999997e-7'],
    ['3eb0c6f7a0b5ed8d', '0.000001'],
    ['41b3de4355555553', '333333333.3333332'],
    ['41b3de4355555554', '333333333.33333325'],
    ['41b3de4355555555', '333333333.3333333'],
    ['41b3de4355555556', '333333333.3333334'],
    ['41b3de4355555557', '333333333.33333343'],
    ['becbf647612f3696', '-0.0000033333333333333333'],
    ['43143ff3c1cb0959', '1424953923781206.2'],
);

subtest 'ECMAScript number formatting' => sub {
    for my $case (@numbers) {
        my ($hex, $expected) = @$case;
        my $value = unpack('d>', pack('H16', $hex));
        is(Spreadsheet::JSSS::JSON::format_number($value), $expected, "$hex is $expected");
    }
    # Binade boundaries, where the nearest p-digit string may not round-trip.
    is(Spreadsheet::JSSS::JSON::format_number(2**-24), '5.960464477539063e-8',   '2^-24');
    is(Spreadsheet::JSSS::JSON::format_number(2**-44), '5.684341886080802e-14',  '2^-44');
    is(Spreadsheet::JSSS::JSON::format_number(2**89),  '6.189700196426902e+26',  '2^89');
    is(Spreadsheet::JSSS::JSON::format_number(0.1 + 0.2), '0.30000000000000004', '0.1+0.2');
    is(Spreadsheet::JSSS::JSON::format_number(1.5),    '1.5',  '1.5');
    is(Spreadsheet::JSSS::JSON::format_number(12999),  '12999', 'integer');
    is(Spreadsheet::JSSS::JSON::format_number(-25),    '-25',  'negative integer');
    is(Spreadsheet::JSSS::JSON::format_number(1e-7),   '1e-7', '1e-7');
};

subtest 'canonical encoding' => sub {
    my $row = $JSON->decode('[ "a\\/b\\u00e9\\u001f\\"\\\\\\b\\f\\n\\r\\t" , 1.50 , 1E2, true, null, {"value":1,"formula":"a"} ]');
    is(
        $JSON->encode_canonical($row),
        qq(["a/bé\\u001f\\"\\\\\\b\\f\\n\\r\\t",1.5,100,true,null,{"formula":"a","value":1}]),
        'JCS row'
    );
    is($JSON->encode_canonical([12, "12", undef]), '[12,"12",null]', 'plain Perl number and string');
    is($JSON->encode_canonical({"\x{20AC}" => 1, "\x{1F600}" => 2, 'b' => 3}),
        qq({"b":3,"\x{20AC}":1,"\x{1F600}":2}), 'member names sorted by code units');
    is($JSON->encode_canonical({"\x{FB33}" => 1, "\x{1F600}" => 2}),
        qq({"\x{1F600}":2,"\x{FB33}":1}), 'astral character sorts before U+FB33 in UTF-16');
};

done_testing;
