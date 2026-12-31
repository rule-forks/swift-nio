// ===----------------------------------------------------------------------===//
//
// This source file is part of the SwiftNIO open source project
//
// Copyright (c) 2022 Apple Inc. and the SwiftNIO project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of SwiftNIO project authors
//
// SPDX-License-Identifier: Apache-2.0
//
// ===----------------------------------------------------------------------===//

// Changed by rule.codes: names and values are checked by the types of IETF RFC 9110.

import IETF_RFC_9110

extension HTTPHeaders {
    var areValidToSend: Bool {
        self.headers.allSatisfy { name, value in
            (try? IETF.RFC.`9110`.Field.Name(name)) != nil && (try? IETF.RFC.`9110`.Field.Value(value)) != nil
        }
    }
}
