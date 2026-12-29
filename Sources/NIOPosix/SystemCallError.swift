// ===----------------------------------------------------------------------===//
//
// This source file is part of the SwiftNIO open source project
//
// Copyright (c) 2017-2024 Apple Inc. and the SwiftNIO project authors
// Licensed under Apache License v2.0
//
// See LICENSE.txt for license information
// See CONTRIBUTORS.txt for the list of SwiftNIO project authors
//
// SPDX-License-Identifier: Apache-2.0
//
// ===----------------------------------------------------------------------===//

// Added by rule.codes: the errors of the calls in `Posix+SystemCalls.swift`.

#if canImport(Darwin) || os(Linux)

    import Kernel

    internal protocol SystemCallError: Swift.Error {
        var number: CInt { get }
    }

    extension Kernel.Socket.Error: SystemCallError {
        var number: CInt { self.code.posix ?? EINVAL }
    }

    extension Kernel.IO.Read.Error: SystemCallError {
        var number: CInt { self.code.posix ?? EINVAL }
    }

    extension Kernel.IO.Write.Error: SystemCallError {
        var number: CInt { self.code.posix ?? EINVAL }
    }

    extension Kernel.Socket.Shutdown.Error: SystemCallError {
        var number: CInt {
            switch self {
            case .platform(let error): error.code.posix ?? EINVAL
            }
        }
    }

    extension Kernel.File.Control.Error: SystemCallError {
        var number: CInt {
            switch self {
            case .handle(let error): error.code.posix ?? EBADF
            case .platform(let error): error.code.posix ?? EINVAL
            }
        }
    }

    extension Kernel.Close.Error: SystemCallError {
        var number: CInt {
            switch self {
            case .handle(let error): error.code.posix ?? EBADF
            case .platform(let error): error.code.posix ?? EINVAL
            }
        }
    }

#endif
