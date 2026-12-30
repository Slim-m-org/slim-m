// SPDX-License-Identifier: LicenseRef-PolyForm-Noncommercial-1.0.0
/// What the two keychains say to a program signed the way the Mac download is: ad-hoc, without a team.
import Foundation
import Security

for protected in [true, false] {
  var item: [CFString: Any] = [
    kSecClass: kSecClassGenericPassword, kSecAttrService: "lab-keychain-probe", kSecAttrAccount: "\(protected)",
  ]
  if protected { item[kSecUseDataProtectionKeychain] = true }
  SecItemDelete(item as CFDictionary)
  var new = item
  new[kSecValueData] = Data("x".utf8)
  let added = SecItemAdd(new as CFDictionary, nil)
  print("data protection \(protected): add \(added), read \(SecItemCopyMatching(item as CFDictionary, nil))")
  SecItemDelete(item as CFDictionary)
}
