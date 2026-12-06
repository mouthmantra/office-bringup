// Reproduce App-V's policy schemas against Wine's msxml: xs:pattern values that
// use Microsoft's \uXXXX escapes must load into a schema cache (install error
// 30175-45 when they don't) and then validate the way native msxml does.
// Run: wine cscript //nologo msxml-xsd-pattern-check.js
var NS = "urn:soda-xsd-pattern-test";

function mkdoc() {
  var d = new ActiveXObject("Msxml2.DOMDocument.6.0");
  d.async = false;
  return d;
}

function pattern_schema(pattern) {
  return '<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema" targetNamespace="' + NS +
         '" xmlns="' + NS + '" elementFormDefault="qualified">' +
         '<xs:element name="Name"><xs:simpleType><xs:restriction base="xs:string">' +
         '<xs:pattern value="' + pattern + '"/>' +
         '</xs:restriction></xs:simpleType></xs:element></xs:schema>';
}

var failures = 0;

// pattern: the xs:pattern value as it appears in the schema text
// cases:   [value, expected-valid] pairs
function check(label, pattern, cases) {
  var xsd = mkdoc();
  if (!xsd.loadXML(pattern_schema(pattern))) {
    WScript.Echo("FAIL " + label + ": schema text did not parse: " + xsd.parseError.reason);
    failures++;
    return;
  }
  var cache = new ActiveXObject("Msxml2.XMLSchemaCache.6.0");
  try {
    cache.add(NS, xsd);
  } catch (e) {
    WScript.Echo("FAIL " + label + ": XMLSchemaCache.add threw 0x" + (e.number >>> 0).toString(16));
    failures++;
    return;
  }
  for (var i = 0; i < cases.length; i++) {
    var doc = mkdoc();
    doc.validateOnParse = false;
    doc.schemas = cache;
    doc.loadXML('<Name xmlns="' + NS + '">' + cases[i][0] + '</Name>');
    var valid = doc.validate().errorCode == 0;
    var ok = valid == cases[i][1];
    if (!ok) failures++;
    WScript.Echo((ok ? "ok   " : "FAIL ") + label + ": '" + cases[i][0] + "' " +
                 (valid ? "valid" : "invalid") + " (expected " + (cases[i][1] ? "valid" : "invalid") + ")");
  }
}

// Control characters and '|' are excluded; the range starts at \u0000 like App-V's.
check("range from NUL", "[^\\u0000-\\u001F\\u007C]+",
      [["abc", true], ["a|b", false]]);
// . is '.', a regex metacharacter: it must stay a literal dot after unescaping.
check("escaped metachar", "a\\u002Eb",
      [["a.b", true], ["axb", false]]);
// A surrogate pair escape stands for one astral character (U+1F600).
check("surrogate pair", "x\\uD83D\\uDE00y",
      [["x&#x1F600;y", true], ["xy", false]]);
// An ordinary escape such as \d must be left alone.
check("plain escapes kept", "\\d{3}",
      [["123", true], ["12a", false]]);

WScript.Echo(failures ? failures + " check(s) failed" : "all checks passed");
WScript.Quit(failures ? 1 : 0);
