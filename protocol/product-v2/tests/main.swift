import Foundation
let fixture = try JSONSerialization.jsonObject(with: Data(contentsOf: URL(fileURLWithPath: "protocol/product-v2/fixtures/delivery.json"))) as! [String:Any]
let raw = try JSONSerialization.data(withJSONObject: fixture["snapshot"]!)
var value = try JSONDecoder().decode(CompanionSnapshot.self,from: raw)
let encoder = JSONEncoder()
encoder.outputFormatting = [.sortedKeys]
for n in [1,3,4] {
    var next = value.withSequence(UInt64(n))
    next.instanceID = "mac"
    if n == 4 { next.actionAck=41; next.actionOK=true }
    print(String(data:try encoder.encode(next),encoding:.utf8)!)
}
