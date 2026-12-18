//
//  XPCLightRenderServiceProtocol.swift
//  SyntaxHighlightRenderXPC
//
//  Created by Sbarex on 26/11/2019.
//  Copyright © 2019 sbarex. All rights reserved.
//
//
//  This file is part of SyntaxHighlight.
//  SyntaxHighlight is free software: you can redistribute it and/or modify
//  it under the terms of the GNU General Public License as published by
//  the Free Software Foundation, either version 3 of the License, or
//  (at your option) any later version.
//
//  SyntaxHighlight is distributed in the hope that it will be useful,
//  but WITHOUT ANY WARRANTY; without even the implied warranty of
//  MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE. See the
//  GNU General Public License for more details.
//
//  You should have received a copy of the GNU General Public License
//  along with SyntaxHighlight. If not, see <http://www.gnu.org/licenses/>.

import Foundation
import OSLog
import AppKit

// This object implements the protocol which we have defined. It provides the actual behavior for the service. It is 'exported' by the service to make it available to the process hosting the service over an NSXPCConnection.

class XPCLightRenderService: SCSHBaseXPCService, XPCLightRenderServiceProtocol {
    /// Languages parsed once per process (a service object is created for every connection, that is every preview).
    static let highlightLanguages: [String: [String]] = {
        let log = OSLog(subsystem: Bundle.main.bundleIdentifier!, category: "quicklook.xpc-service")
        guard let file = Bundle.main.url(forResource: "languages", withExtension: "json") else {
            os_log(.error, log: log, "Missing languages.json file on the main Bundle!")
            return [:]
        }
        do {
            return try SCSHBaseXPCService.parseHighlightLanguages(file: file)
        } catch {
            os_log(.error, log: log, "Unable to parse %{public}@: %{public}@", file.path, error.localizedDescription)
            return [:]
        }
    }()
    
    var highlightLanguages: [String: [String]] {
        return Self.highlightLanguages
    }
    
    /// True while the settings loaded by init or reloadSettings have not been used by a preview yet.
    /// Rendering mutates the settings (per-file special settings), so they are reloaded before any later preview.
    private var hasFreshSettings = true
    private let settingsLock = NSLock()
    
    func reloadSettings() {
        settingsLock.lock()
        defer {
            settingsLock.unlock()
        }
        self.settings = type(of: self).initSettings()
        hasFreshSettings = true
    }
    
    func colorize(url: URL, refreshingSettings: Bool, withReply reply: @escaping (Data, NSDictionary, Error?) -> Void) {
        settingsLock.lock()
        // Settings loaded when the connection was opened (or just reloaded) are still current: no second load.
        if refreshingSettings && !hasFreshSettings {
            self.settings = type(of: self).initSettings()
        }
        hasFreshSettings = false
        settingsLock.unlock()
        
        // Log only in debug mode: otherwise every preview creates, appends to and deletes a log file.
        let logFile = self.settings.isDebug ? Self.initLog(forSettings: self.settings) : nil
        defer {
            if let logFile = logFile {
                Self.doneLog(logFile, forSettings: self.settings)
            }
        }
        do {
            let r = try type(of: self).colorize(url: url, settings: self.settings, highlightBin: self.getEmbeddedHighlight(), dataDir: self.dataDir, rsrcEsc: self.rsrcEsc, dos2unixBin: self.bundle.path(forResource: "dos2unix", ofType: nil), highlightLanguages: self.highlightLanguages, extraCss: self.getGlobalCSS(), overridingSettings: nil, logFile: logFile, logOs: self.log)
            reply(r.data, r.settings.toDictionary() as NSDictionary, nil)
        } catch {
            let custom_settings = SettingsRendering(globalSettings: self.settings, format: nil)
            custom_settings.isError = true
            
            var s = ""
            if settings.format == .html {
                s += "<pre>" + error.localizedDescription + "</pre>\n"
            } else {
                s += error.localizedDescription + "\n"
            }
            if let logFile = logFile, let log = try? String(contentsOf: logFile) {
                if settings.format == .html {
                    s += "<hr />log dump: \n<pre>\(log)</pre>\n"
                } else {
                    s += "\nlog dump: \n\(log)\n"
                }
            }
            
            reply(s.toData(settings: custom_settings, cssFile: self.getGlobalCSS()), custom_settings.toDictionary() as NSDictionary, nil /* error */)
        }
    }
}
