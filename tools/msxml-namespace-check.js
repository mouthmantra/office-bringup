// Reproduce Office's AppX "refresh Extensions" step against Wine's msxml.
function mk() { var d = new ActiveXObject("Msxml2.DOMDocument.6.0"); d.async = false;
  d.setProperty("SelectionLanguage", "XPath");
  d.setProperty("SelectionNamespaces", "xmlns:appx='http://schemas.microsoft.com/appx/2010/manifest' xmlns:appv='http://schemas.microsoft.com/appv/2010/manifest'"); return d; }
var doc = mk();
doc.loadXML('<Package xmlns="http://schemas.microsoft.com/appx/2010/manifest" xmlns:appv="http://schemas.microsoft.com/appv/2010/manifest">' +
            '<appv:Extensions><appv:Extension Category="X"><appv:Name>a</appv:Name></appv:Extension></appv:Extensions></Package>');
var root = doc.documentElement;
var ext = root.selectSingleNode("//appv:Extensions");
var xml = ext.xml;
WScript.Echo("1. ext.xml = " + xml);
var tmp = mk();
var parsed = tmp.loadXML(xml);
WScript.Echo("2. loadXML returned " + parsed + (parsed ? "" : " (" + tmp.parseError.reason + ")"));
if (parsed) {
  var repl = tmp.documentElement;
  WScript.Echo("3. reparsed namespaceURI = '" + repl.namespaceURI + "'");
  ext.parentNode.replaceChild(repl, ext);
  WScript.Echo("4. after replaceChild, //appv:Extensions matches: " + root.selectNodes("//appv:Extensions").length);
}
try { root.removeChild(ext); WScript.Echo("5. removeChild(old ext) ok"); }
catch (e) { WScript.Echo("5. removeChild(old ext) failed: 0x" + (e.number >>> 0).toString(16)); }
