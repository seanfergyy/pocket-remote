import Foundation

@main
struct AddressTests {
    static func main() {
        let good = URL(string: "https://my-mac.tail1.ts.net:8443")!
        for text in ["https://my-mac.tail1.ts.net:8443", " https://MY-MAC.tail1.ts.net:8443/ \n", "my-mac.tail1.ts.net", "HTTPS://my-mac.tail1.ts.net"] {
            precondition(Address.parse(text) == Address(url: good, code: nil), text)
        }
        let scanned = Address.parse("https://my-mac.tail1.ts.net:8443/#1.ABCD2345")
        precondition(scanned == Address(url: good, code: "ABCD2345") && scanned?.host == "my-mac.tail1.ts.net")
        for text in ["", "http://my-mac.tail1.ts.net:8443", "https://my-mac.tail1.ts.net:443", "https://evil.example",
                     "https://my-mac.tail1.ts.net.evil.example", "https://my-mac.tail1.ts.net@evil.example",
                     "https://a:b@my-mac.tail1.ts.net", "https://evil.example/my-mac.tail1.ts.net", "https://ts.net", "https://tail1.ts.net",
                     "https://my-mac.tail1.ts.net/path", "https://my-mac.tail1.ts.net?x=1", "https://my-mac.tail1.ts.net#x",
                     "https://my-mac.tail1.ts.net/#2.ABCD2345", "https://my-mac.tail1.ts.net/#1.", "https://my-mac.tail1.ts.net/#1.abcd2345",
                     "https://my-mac.tail1.ts.net/#1.ABCD-2345", "https://my-mac.tail1.ts.net/#1.ABCDEFGHJKMNP", "https://my-mac..ts.net",
                     "https://m\u{0430}c.tail1.ts.net", "https://evil.example\\@my-mac.tail1.ts.net", "javascript:alert(1)",
                     "http://127.0.0.1:8787", "https://127.0.0.1:8443", "https://x.trycloudflare.com"] {
            precondition(Address.parse(text) == nil, text)
        }
        print("iPhone address and QR code checks passed.")
    }
}
