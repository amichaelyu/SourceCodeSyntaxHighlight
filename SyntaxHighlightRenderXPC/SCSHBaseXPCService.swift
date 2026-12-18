//
//  SCSHBaseXPCService.swift
//  SourceCodeSyntaxHighlight
//
//  Created by Sbarex on 28/11/2019.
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
import Cocoa
import OSLog
import UniformTypeIdentifiers

@objc
class SCSHBaseXPCService: NSObject {
    // MARK: - Class properties
    
    static let XPCDomain: String = "com.michaelyu.SourceCodeSyntaxHighlight"
    
    static let serviceBundle: Bundle = {
        if Bundle.main.bundlePath.hasSuffix(".xpc") || Bundle.main.bundlePath.hasSuffix(".appex") {
            // This is an xpc/appex extension.
            var url = Bundle.main.bundleURL
            while url.pathExtension != "app" {
                let u = url.path
                url.deleteLastPathComponent()
                if u == url.path {
                    return Bundle.main
                }
            }
            url.appendPathComponent("Contents")
            
            if let appBundle = Bundle(url: url) {
                return appBundle
            }
        }
        return Bundle.main
    }()
    
    /// Return the folder for the application support files.
    class var applicationSupportUrl: URL? {
        return FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?.appendingPathComponent("Syntax Highlight")
    }
    
    // MARK: - Class methods
    
    internal class func initSettings() -> Settings {
        let settings = Settings(defaultsDomain: XPCDomain)
        
        if let dir = self.getCustomStylesUrl(createIfMissing: false) {
            settings.populateCSS(cssFolder: dir)
        }
        settings.populateAllSpecialSettings(supportFolder: applicationSupportUrl, serviceBundle: self.serviceBundle)
        
        return settings
    }
    
    // MARK: - Instance properties
    
    /// Get the Bundle with the resources.
    /// For the host app return the main Bundle. For the xpc/appex return the bundle of the hosting app.
    lazy var bundle: Bundle = {
        return type(of: self).serviceBundle
    }()
    
    internal let log = {
        return OSLog(subsystem: Bundle.main.bundleIdentifier!, category: "quicklook.xpc-service")
    }()
    
    var settings: Settings
    
    lazy fileprivate(set) var rsrcEsc: String = {
        return self.bundle.resourceURL!.path
    }()
    
    lazy var dataDir: String? = {
        return self.bundle.path(forResource: "share", ofType: nil, inDirectory: "highlight")
    }()
    
    // MARK: - Init
    
    override init() {
        settings = type(of: self).initSettings()
        super.init()
    }
    
    
    // MARK: - Highlight
    
    /// Get the path of the embedded highlight.
    /// - returns: The path of the embedded highlight.
    func getEmbeddedHighlight() -> String {
        if let path = self.bundle.path(forResource: "highlight", ofType: nil, inDirectory: "highlight/bin") {
            return path
        } else {
            return ""
        }
    }
    
    
    // MARK: - Colorize
    /// Get the global CSS file.
    func getGlobalCSS() -> URL? {
        if #available(macOS 12.0, *) {
            return self.bundle.url(forResource: "style2", withExtension: "css", subdirectory: "highlight")
        } else {
            return self.bundle.url(forResource: "style", withExtension: "css", subdirectory: "highlight")
        }
    }
    
    /// Get all settings need to call colorize.sh.
    func getColorizeArguments(url: URL, custom_settings: SettingsRendering) throws -> ColorizeArguments {
        let colorize = try (type(of: self)).getColorizeArguments(url: url, custom_settings: custom_settings, highlightBin: self.getEmbeddedHighlight(), dataDir: self.dataDir, extraCss: self.getGlobalCSS())
        
        return colorize
    }
    
    class func getColorizeArguments(url: URL, custom_settings: SettingsRendering, highlightBin: String, dataDir: String?, extraCss: URL?) throws -> ColorizeArguments {
        let colorize = try ColorizeArguments(highlight: highlightBin, dataDir: dataDir, url: url, custom_settings: custom_settings, extraCss: extraCss)
        
        return colorize
    }
    
    /// Maximum number of bytes shown by the hex dump of binary files.
    static let maxHexDumpData: UInt64 = 256 * 1024
    
    /// Check if a file has only one line.
    /// Only the first `limit` bytes are read: a longer first line counts as a one-line file.
    class func checkOneLineFile(_ url: URL, limit: Int = 1024 * 1024) -> Bool {
        guard let handle = try? FileHandle(forReadingFrom: url) else {
            return false
        }
        defer {
            try? handle.close()
        }
        guard let data = try? handle.read(upToCount: limit), !data.isEmpty else {
            return false
        }
        guard let newline = data.firstIndex(of: UInt8(ascii: "\n")) else {
            return true
        }
        // One line only if nothing follows the first line break.
        guard newline == data.index(before: data.endIndex) else {
            return false
        }
        let rest = try? handle.read(upToCount: 1)
        return rest?.isEmpty ?? true
    }
    
    /// Colorize a source file.
    /// - parameters:
    ///   - url: File url to colorize.
    ///   - custom_settings: Settings for the rendering.
    ///   - colorize: ColorizeArguments.
    ///   - rsrcEsc: Path for the resources folder that contain the highlight dir.
    ///   - dos2unix: Path of the dos2unix binary.
    ///   - logOs: OSLog.
    class func doColorize(url: URL, custom_settings: SettingsRendering, colorize: inout ColorizeArguments, rsrcEsc: String, dos2unix: String?, logOs: OSLog?) throws -> (result: ShellTask.TaskResult, settings: SettingsRendering) {
        if let logOs = logOs {
            os_log(.debug, log: logOs, "colorizing %{public}@", url.path)
        }
        try? "Start colorizing \(url.path) …".appendLine(to: custom_settings.logFile)
                
        let directory = NSTemporaryDirectory()
        /// Temp file for the css style.
        var temporaryCSSFile: URL? = nil
        /// Temp file for the theme.
        var temporaryThemeFile: URL? = nil
        
        defer {
            if let logFile = custom_settings.logFile {
                var log = "";
                log += "OS Appearance: \(custom_settings.isOSThemeLight() ? "light" : "dark")"
                
                // Log the custom theme.
                if let theme = colorize.inlineTheme, !theme.isEmpty {
                    log += "\n\n#######\n# Custom Theme:\n\(theme)\n\n#######"
                }
                // Log the custom style.
                if let css = colorize.inlineCSS {
                    log += "\n\n#######\n# Custom CSS:\n\(css)\n\n#######"
                }
                
                log += "\n\n#######\n# ENV:\n"
                for (k, v) in colorize.env {
                    log += "\(k)=\(v)\n"
                }
                log += "\n\n####### ENV end\n"
                
                try? log.appendLine(to: logFile)
            }
            
            if let url = temporaryCSSFile {
                do {
                    // Delete the temporary css.
                    try FileManager.default.removeItem(at: url)
                } catch {
                    if let logOs = logOs {
                        os_log(.error, log: logOs, "Unable to delete the temporary CSS file %{public}@: %{public}@", url.path, error.localizedDescription)
                    }
                    try? "ERROR: unable to delete the temporary CSS file \(url.path): \(error.localizedDescription)".appendLine(to: custom_settings.logFile)
                    // print(error)
                }
            }
            if let url = temporaryThemeFile {
                do {
                    // Delete the temporary theme file.
                    try FileManager.default.removeItem(at: url)
                } catch {
                    if let logOs = logOs {
                        os_log(.error, log: logOs, "Unable to delete the temporary theme file %{public}@: %{public}@", url.path, error.localizedDescription)
                    }
                    try? "ERROR: unable to delete the temporary theme file \(url.path): \(error.localizedDescription)".appendLine(to: custom_settings.logFile)
                    // print(error)
                }
            }
        }
        
        var css = colorize.inlineCSS ?? ""
        if custom_settings.isWordWrapped && custom_settings.isWordWrappedSoft {
            css += "pre.hl { white-space: pre-wrap }"
        }
        
        if custom_settings.format == .html, !css.isEmpty {
            temporaryCSSFile = URL(fileURLWithPath: directory).appendingPathComponent(NSUUID().uuidString).appendingPathExtension("css")
            do {
                try css.write(to: temporaryCSSFile!, atomically: false, encoding: .utf8)
                colorize.arguments.append("--style-infile=\(temporaryCSSFile!.path)")
            } catch {
                temporaryCSSFile = nil
            }
        }
        
        if let inline_theme = colorize.inlineTheme, !inline_theme.isEmpty {
            // Use a temporary file for the theme.
            temporaryThemeFile = URL(fileURLWithPath: directory).appendingPathComponent(NSUUID().uuidString).appendingPathExtension("theme")
            do {
                try inline_theme.write(to: temporaryThemeFile!, atomically: true, encoding: .utf8)
                colorize.arguments.append("--style=\(temporaryThemeFile!.path)")
            } catch {
                temporaryThemeFile = nil
            }
        }
        
        colorize.env.merge([
            // Highlight path
            "pathHL": colorize.highlight,
            "pathDos2unix": dos2unix ?? "dos2unix",
            
            "extraFlagsHL": colorize.arguments.joined(separator: "•"),
        ]) { (_, new) in new }
        
        /// Command to execute.
        let cmd: String
        let result: ShellTask.TaskResult
        
        if (colorize.env["preprocessorHL"] ?? "").isEmpty && (colorize.env["convertEOL"] ?? "").isEmpty && (colorize.env["useLSP"] ?? "").isEmpty {
            // Nothing needs the shell: run highlight directly instead of sh, env, zsh, sed, cat and date.
            cmd = colorize.highlight.g_shell_quote() + " " + url.path.g_shell_quote()
            if let logOs = logOs {
                os_log(.debug, log: logOs, "running highlight on %{public}@", url.path)
            }
            result = try self.runHighlight(url: url, colorize: colorize, maxData: custom_settings.maxData, logFile: custom_settings.logFile)
        } else {
            let script = "\(rsrcEsc)/highlight/colorize.sh"
            cmd = script.g_shell_quote() + " " + url.path.g_shell_quote()
            
            try? "Executing \(cmd)".appendLine(to: custom_settings.logFile)
            
            if let logOs = logOs {
                os_log(.debug, log: logOs, "cmd = %{public}@", cmd)
                os_log(.debug, log: logOs, "env = %@", colorize.env)
            }
            
            result = try ShellTask.runTask(command: "/bin/zsh", arguments: ["-f", script, url.path], env: colorize.env)
        }
            
        if result.exitCode != 0 {
            if let logOs = logOs {
                os_log(.error, log: logOs, "Syntax Highlight: highlight failed with exit code %d. Command was (%{public}@).", result.exitCode, cmd)
            }
            try? "ERROR: highlight failed with exit code \(result.exitCode): \(result.errorOutput() ?? "")".appendLine(to: custom_settings.logFile)
            
            let e = SCSHError.shellError(cmd: cmd, exitCode: result.exitCode, stdOut: result.output() ?? "", stdErr: result.errorOutput() ?? "", message: "Syntax Highlight: highlight failed with exit code \(result.exitCode). Command was (\(cmd)).\n\(result.errorOutput() ?? "")\n\(result.output() ?? "")")
            
            throw e
        } else {
            let final_settings = SettingsRendering(settings: custom_settings.toDictionary())
            final_settings.themeName = colorize.theme
            final_settings.backgroundColor = colorize.backgroundColor
            
            if let css = colorize.inlineCSS {
                final_settings.css = css
            }
            
            if custom_settings.isDebug {
                let u = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Desktop/colorize").appendingPathExtension(final_settings.format == .html ? "html" : "rtf")
                do {
                    try result.data.write(to: u)
                } catch {
                    if let logOs = logOs {
                        os_log(.error, log: logOs, "Unable to create the log output file %{public}@: %{public}@", u.path, error.localizedDescription)
                    }
                    try? "ERROR: unable to create the log output file \(u.path): \(error.localizedDescription)".appendLine(to: custom_settings.logFile)
                }
            }
            
            final_settings.isLight = final_settings.isOSThemeLight()
            
            return (result: result, settings: final_settings)
        }
    }
    
    /// Highlight a file
    /// - parameters:
    ///   - url: File to highlight.
    ///   - settings: Base settings.
    ///   - highlightBin: Path of highlight executable.
    ///   - dataDir: Data dir for highlight resources.
    ///   - rsrcEsc: Path for the resources folder that contain the highlight dir.
    ///   - dos2unix: Path of the dos2unix binary.
    ///   - highlightLanguages:
    ///   - extraCss: Url of extra style sheet to embed in the output.
    ///   - logFile: File to save the log.
    ///   - logOs: OSLog.
    class func colorize(url: URL, settings: Settings, highlightBin: String, dataDir: String?, rsrcEsc: String, dos2unixBin: String?, highlightLanguages: [String: [String]], extraCss: URL?, overridingSettings: [String: AnyHashable]?, logFile: URL?, logOs: OSLog?) throws -> (data: Data, settings: SettingsRendering) {
        
        try? "Start processing \(url.path) …".appendLine(to: logFile)

#if SCSH_MARKDOWN
        // Markdown files are rendered as formatted HTML (see MarkdownRenderer.swift),
        // unless syntax highlighting is disabled for their type: then they are shown as plain text.
        if MarkdownRenderer.isMarkdown(url: url), !(settings.searchUTI(for: url).flatMap { settings.utiSettings[$0]?.isHighlightDisabled } ?? false) {
            return try MarkdownRenderer.render(url: url, settings: settings, highlightBin: highlightBin, dataDir: dataDir, rsrcEsc: rsrcEsc, overridingSettings: overridingSettings, logFile: logFile, logOs: logOs)
        }
#endif

        var uti = settings.searchUTI(for: url)
        var plain: PlainSettings?
        let attributes: MagicAttributes?
        if uti == nil {
            let u = UTI(URL: url)
            if let u = u, let _ = SettingsFormat.getSpecialSettingsFile(uti: u.UTI, supportFolder: self.applicationSupportUrl, serviceBundle: self.serviceBundle) {
                uti = u.UTI
                try? "No settings found for the file UTI (\(u.UTI)) but a customized plist file exists.".appendLine(to: logFile)
                plain = nil
                attributes = nil
            } else if let u = u, let _ = settings.utiSettings[u.UTI] {
                uti = u.UTI
                plain = nil
                attributes = nil
            } else {
                try? "No settings found for the file UTI (\(u?.UTI ?? ""))".appendLine(to: logFile)
                attributes = MagicAttributes(url: url, logFile: logFile)
                plain = settings.searchPlainSettings(for: url, mimeType: attributes?.mimeType)
                if !(plain?.UTI.isEmpty ?? true) {
                    uti = plain!.UTI
                }
            
                if uti=="auto" || uti == nil, let attributes = attributes {
                    if #available(macOS 11.0, *) {
                        if let u = UTType(mimeType: attributes.mimeType) {
                            uti = u.identifier
                        }
                    } else {
                        if let utiType = UTTypeCreatePreferredIdentifierForTag(kUTTagClassMIMEType, attributes.mimeType as CFString, nil)?.takeRetainedValue() {
                            // Set the uti from the recognized mime.
                            uti = utiType as String
                        }
                    }
                }
                var syntax = "auto"
                if plain == nil || plain?.syntax == "auto", let u = uti {
                    // Set the syntax from the extension associated to the UTI.
                    let uu = UTI(u)
                    let languages = highlightLanguages
                    var langs: [(langs: [String], weight: Int)] = []
                    // Assign a weight to all compatible languages
                    for l in languages {
                        guard !l.value.isEmpty else {
                            continue
                        }
                        var weight = 0
                        if let index = uu.extensions.firstIndex(of: l.value.first!) {
                            weight = index == 0 ? 1000 : 1000 - index * 10
                        } else {
                            for e in uu.extensions {
                                if let index = l.value.firstIndex(of: e) {
                                    weight = max(weight, index == 0 ? 100 : 100 - index * 10)
                                }
                            }
                        }
                        guard weight > 0 else {
                            continue
                        }
                        langs.append((langs: l.value, weight: weight))
                    }
                    langs.sort(by: { $0.weight < $1.weight })
                    syntax = langs.first?.langs.first ?? "txt"
                    
                    if syntax == "" {
                        syntax = "txt"
                    }
                }
                
                if plain == nil {
                    plain = PlainSettings(patternFile: ".*", patternMime: "", isRegExp: true, isCaseInsensitive: false, UTI: "public.data", syntax: syntax)
                }
            }
        } else {
            plain = nil
            attributes = nil
        }
        
        let custom_settings: SettingsRendering
        
        if let uti = uti {
            try? "Detected UTI: \(uti)".appendLine(to: logFile)
            let utiSettings = settings.utiSettings[uti] ?? settings.createSettings(forUTI: uti)
            
            if !utiSettings.isCSSPopulated, let dir = self.getCustomStylesUrl(createIfMissing: false) {
                utiSettings.populateCSS(fromFolder: dir)
            }
            
            settings.setSpecialSettings(url: url, in: utiSettings)
            custom_settings = SettingsRendering(globalSettings: settings, format: utiSettings)
        } else {
            var utiSettings: SettingsFormat? = SettingsFormat(settings: [:])
            if !settings.setSpecialSettings(url: url, in: utiSettings!) {
                utiSettings = nil
            }
            custom_settings = SettingsRendering(globalSettings: settings, format: utiSettings)
        }
        
        custom_settings.logFile = logFile
        
        if let overridingSettings = overridingSettings, !overridingSettings.isEmpty {
            custom_settings.override(fromDictionary: overridingSettings)
        }
        
        if custom_settings.isVCS, let diff = self.getVCSDiff(url: url, settings: custom_settings) {
            custom_settings.vcsDiff = diff
            // print(diff)
        }
        
        if plain != nil {
            try? "File recognized as plain data.".appendLine(to: custom_settings.logFile)
            var st = stat()
            stat(url.path, &st)
            guard st.st_size > 0 else {
                try? "\tThe file is empty.".appendLine(to: custom_settings.logFile)
                // TODO: Show empty file warning also for files with extension.
                let data = "Syntax Highlight: the file is empty.".toData(settings: custom_settings, cssFile: extraCss)
                return (data: data, settings: custom_settings)
            }
            
            if !plain!.syntax.isEmpty {
                custom_settings.isSyntaxDefined = true
                custom_settings.syntax = plain!.syntax
                try? "\tAdopted syntax: \(custom_settings.syntax)".appendLine(to: logFile)
            }
            
            guard let attributes = attributes else {
                custom_settings.isError = true
                let data = "Syntax Highlight: could not determine the file attributes.".toData(settings: custom_settings, cssFile: extraCss)
                return (data: data, settings: custom_settings)
            }
            
            if #available(macOS 12.0, *) {
                custom_settings.isPDF = attributes.isPDF
                if attributes.isPDF {
                    try? "\tFile is handled as PDF (\(attributes.mimeType)).".appendLine(to: custom_settings.logFile)
                }
                custom_settings.isMovie = attributes.isMovie
                if attributes.isMovie {
                    try? "\tFile is handled as movie (\(attributes.mimeType)).".appendLine(to: custom_settings.logFile)
                }
                custom_settings.isAudio = attributes.isAudio
                if attributes.isAudio {
                    try? "\tFile is handled as audio (\(attributes.mimeType)).".appendLine(to: custom_settings.logFile)
                }
            }
            
            guard !attributes.isImage else {
                if #available(macOS 12.0, *) {
                    try? "\tFile is handled as image (\(attributes.mimeType)).".appendLine(to: custom_settings.logFile)
                    let img_type = attributes.mimeType.dropFirst("image/".count)
                    if (["jpeg", "gif", "png", "heif", "heic"].contains(img_type)) {
                        custom_settings.isImage = true
                    }
                }
                custom_settings.format = .html
                do {
                    let fileData = try Data.init(contentsOf: url)
                    let fileStream = fileData.base64EncodedString()
                    
                        custom_settings.isCSSDefined = true
                    custom_settings.css += """
img {
    max-width: 100%;
    max-height: 100%;
    width: auto;
    height: auto;
}
"""
                    let s = "<img src='data:\(attributes.mimeType);base64,\(fileStream)' />".toHTML(settings: custom_settings, cssFile: extraCss)
                    let data = s.data(using: .utf8);
                    return (data: data!, settings: custom_settings)
                } catch {
                    try? "ERROR: unable to read the file.".appendLine(to: custom_settings.logFile)
                    custom_settings.isError = true
                    return (data: "Syntax Highlight: unable to read the file.".toData(settings: custom_settings, cssFile: extraCss), settings: custom_settings)
                }
            }
            
            guard attributes.isTextual else {
                var s = ""
                if custom_settings.isDumpPlainData {
                    // The dump is about four times the size of the data: always limit it.
                    let limit = custom_settings.maxData > 0 ? min(custom_settings.maxData, self.maxHexDumpData) : self.maxHexDumpData
                    let fileSize = UInt64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
                    try? "Dumping hex data… \n\t/usr/bin/xxd -l \(limit) \(url.path)".appendLine(to: custom_settings.logFile)
                    do {
                        let r = try ShellTask.runTask(command: "/usr/bin/xxd", arguments: ["-l", "\(limit)", url.path])
                        if r.isSuccess, var o = r.output() {
                            if fileSize > limit {
                                o += "\n\nOutput truncated: the file (\(fileSize) bytes) exceed the \(limit) bytes limit."
                            }
                            s = attributes.mimeType + "\n\n" + (custom_settings.format == .rtf ? o :  o.htmlEntitites())
                            custom_settings.isWordWrappedHard = true
                            custom_settings.isWordWrapDefined = true
                        } else {
                            s = "ERROR: unable to dump the file. \n\(r.errorOutput() ?? "")"
                            try? s.appendLine(to: custom_settings.logFile)
                            s = "Syntax Highlight: \(s)"
                            custom_settings.isError = true
                        }
                    } catch {
                        s = "ERROR: unable to dump the file."
                        try? s.appendLine(to: custom_settings.logFile)
                        s = "Syntax Highlight: \(s)"
                        custom_settings.isError = true
                    }
                } else {
                    try? "WARNING: could not process a binary file (\(attributes.mimeType))".appendLine(to: custom_settings.logFile)
                    s = "Syntax Highlight: could not process a binary file (\(attributes.mimeType))."
                    custom_settings.isError = true
                    custom_settings.isRenderingSupported = false
                }
                
                let data = s.toData(settings: custom_settings, cssFile: extraCss)
                if custom_settings.isDebug {
                    let u = URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Desktop/colorize").appendingPathExtension(custom_settings.format == .html ? "html" : "rtf")
                    do {
                        try data.write(to: u)
                    } catch {
                        if let logOs = logOs {
                            os_log(.error, log: logOs, "Unable to create the log output file %{public}@: %{public}@", u.path, error.localizedDescription)
                        }
                        try? "ERROR: unable to create the log output file \(u.path): \(error.localizedDescription)".appendLine(to: custom_settings.logFile)
                    }
                }
                return (data: data, settings: custom_settings)
            }
            
            guard attributes.fileEncoding != kCFStringEncodingInvalidId else {
                try? "ERROR: could not determine encoding of the file.".appendLine(to: custom_settings.logFile)
                custom_settings.isError = true
                let data = "Syntax Highlight: could not determine encoding of the file.".toData(settings: custom_settings, cssFile: extraCss)
                return (data: data, settings: custom_settings)
            }
        }
        
        do {
            let isImage: Bool
            if #available(macOS 12.0, *) {
                isImage = custom_settings.isImage
            } else {
                isImage = false
            }
            let isPDF: Bool
            if #available(macOS 12.0, *) {
                isPDF = custom_settings.isPDF
            } else {
                isPDF = false
            }
            
            if !isImage && !isPDF && (!custom_settings.isWordWrapped || !custom_settings.isWordWrappedSoft) && custom_settings.isWordWrappedSoftForOneLineFiles && self.checkOneLineFile(url) {
                custom_settings.isOneLineFileDetected = true
                custom_settings.isWordWrapped = true
                custom_settings.isWordWrappedHard = false
                custom_settings.isWordWrapDefined = true
            }
            
            var colorize = try self.getColorizeArguments(url: url, custom_settings: custom_settings, highlightBin: highlightBin, dataDir: dataDir, extraCss: extraCss)
            
            let result = try self.doColorize(url: url, custom_settings: custom_settings, colorize: &colorize, rsrcEsc: rsrcEsc, dos2unix: dos2unixBin, logOs: logOs)
            return (data: result.result.data, settings: result.settings)
        } catch {
            throw error
            // return (data: error.localizedDescription.data(using: String.Encoding.utf8)!, settings: custom_settings)
        }
    }
    
    // MARK: - Themes
    
    /// Return the url of the folder of the custom themes.
    /// - parameters:
    ///   - create: If the folder don't exists try to create it.
    /// - returns: The url of the custom themes folder. If is requested to create if missing and the creations fail will be return nil.
    class func getCustomThemesUrl(createIfMissing create: Bool = true) -> URL? {
        if let url = self.applicationSupportUrl?.appendingPathComponent("Themes") {
            if create && !FileManager.default.fileExists(atPath: url.path) {
                do {
                    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: nil)
                } catch {
                    return nil
                }
            }
            return url
        } else {
            return nil
        }
    }
    
    // MARK: - Custom styles
    
    /// Return the url of the folder of the custom CSS styles.
    /// - parameters:
    ///   - create: If the folder don't exists try to create it.
    /// - returns: The url of the custom styles folder. If is requested to create if missing and the creations fail will be return nil.
    class func getCustomStylesUrl(createIfMissing create: Bool = true) -> URL? {
        if let url = self.applicationSupportUrl?.appendingPathComponent("Styles") {
            if create && !FileManager.default.fileExists(atPath: url.path) {
                do {
                    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: nil)
                } catch {
                    return nil
                }
            }
            return url
        } else {
            return nil
        }
    }
    
    internal static func parseUnifiedDiff(_ text: String) -> [String] {
        var chunks: [String] = []
        for line in text.split(separator: "\n") {
            guard line.hasPrefix("@@ ") else {
                continue
            }
            var s = line.suffix(from: line.index(line.startIndex, offsetBy: 3))
            guard let idx = s.firstIndex(of: "@") else {
                continue
            }
            s = s.prefix(upTo: idx)
            // print(s)
            chunks.append(String(s).trimmingCharacters(in: .whitespaces))
        }
        return chunks
    }

    static func getGitDiff(url: URL, git: String, log logFile: URL?) -> [String]? {
        guard !git.isEmpty else {
            return nil
        }
        do {
            try? "Getting the git status…".appendLine(to: logFile)
            try? "\(git) diff -U0 \(url.path)".appendLine(to: logFile)
            
            let result = try ShellTask.runTask(command: git, arguments: ["diff", "-U0", "-0", url.path], cwd: url.deletingLastPathComponent().path)
            
            guard result.exitCode == 0, let stringOutput = result.output() else {
                try? "ERROR: could not determine the git status: \(result.exitCode) \(result.errorOutput() ?? "") \(result.output() ?? "")".appendLine(to: logFile)
                return nil
            }
            let chunks = parseUnifiedDiff(stringOutput)
            return chunks
        } catch {
            try? "ERROR: could not determine the git status: \(error.localizedDescription)".appendLine(to: logFile)
            // let e = error
            // print(e)
            return nil
        }
    }

    static func getHgDiff(url: URL, hg: String, log logFile: URL?) -> [String]? {
        guard !hg.isEmpty else {
            return nil
        }
        do {
            try? "Getting the mercurial status…".appendLine(to: logFile)
            try? "\(hg) diff -U0 \(url.path)".appendLine(to: logFile)
            
            let result = try ShellTask.runTask(command: hg, arguments: ["diff", "-U0", url.path], cwd: url.deletingLastPathComponent().path)
            
            guard result.exitCode == 0, let stringOutput = result.output() else {
                try? "ERROR: could not determine the hg status: \(result.exitCode) \(result.errorOutput() ?? "") \(result.output() ?? "")".appendLine(to: logFile)
                return nil
            }
            let chunks = parseUnifiedDiff(stringOutput)
            return chunks
        } catch {
            try? "ERROR: could not determine the hg status: \(error.localizedDescription)".appendLine(to: logFile)
            // let e = error
            // print(e)
            return nil
        }
    }

    static func getSVNDiff(url: URL, svn: String, log logFile: URL?) -> [String]? {
        guard !svn.isEmpty else {
            return nil
        }
        return nil
        // TODO: implement support for SVN diff
    }

    static func getVCSDiff(url: URL, settings: Settings) -> [String]? {
        let log: URL?
        if let settings = settings as? SettingsRendering {
            log = settings.logFile
        } else {
            log = nil
        }
        if let diff = getGitDiff(url: url, git: settings.gitPath, log: log) {
            return diff
        } else if let diff = getHgDiff(url: url, hg: settings.hgPath, log: log) {
            return diff
        } else if let diff = getSVNDiff(url: url, svn: settings.svnPath, log: log) {
            return diff
        } else {
            return nil
        }
    }
    
    static func parseHighlightLanguages(file: URL) throws -> [String: [String]] {
        let data = try Data(contentsOf: file)
        
        let json = JSONDecoder()
        let languages = try json.decode([String: [String]].self, from: data)
        
        return languages
    }
    
    static func initLog(forSettings settings: Settings) -> URL {
        let logFile = settings.isDebug ? URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true).appendingPathComponent("Desktop/colorize.log") : URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true).appendingPathComponent("colorize.log")
        
        // Reset the log file.
        try? "".write(to: logFile, atomically: true, encoding: .utf8)
        return logFile
    }
    
    static func doneLog(_ logFile: URL, forSettings settings: Settings) {
        if !settings.isDebug {
            // Remove the temporary log file.
            try? FileManager.default.removeItem(at: logFile)
        }
    }
}

// MARK: - Direct highlight run

extension SCSHBaseXPCService {
    /// Run `highlight` on a file without the colorize.sh shell pipeline.
    /// Handles the same cases as colorize.sh when there is no preprocessor, EOL conversion or language server:
    /// the language guess, the data limit and the fallback to plain text.
    class func runHighlight(url: URL, colorize: ColorizeArguments, maxData: UInt64, logFile: URL?) throws -> ShellTask.TaskResult {
        var lang = colorize.env["syntaxHL"] ?? ""
        if lang.isEmpty {
            switch url.pathExtension {
            case "graffle", "ps":
                return ShellTask.TaskResult(output: Data(), error: Data("Unsupported file type.".utf8), exitCode: 1)
            case "d":
                lang = "make"
            case "sql":
                if let head = try? FileHandle(forReadingFrom: url), let data = try? head.read(upToCount: 16), data.starts(with: Data("SQLite format 3".utf8)) {
                    // Skip binary sql databases.
                    try? head.close()
                    return ShellTask.TaskResult(output: Data(), error: Data("SQLite database.".utf8), exitCode: 1)
                }
                lang = "sql"
            case "pch", "h":
                let data = (try? FileHandle(forReadingFrom: url))?.readSome(upToCount: 1024 * 1024) ?? Data()
                lang = data.range(of: Data("@interface".utf8)) != nil ? "objc" : "h"
            default:
                lang = url.pathExtension.isEmpty ? url.lastPathComponent : url.pathExtension
            }
        }
        
        var input = url
        var temporaryInput: URL? = nil
        defer {
            if let u = temporaryInput {
                try? FileManager.default.removeItem(at: u)
            }
        }
        
        let fileSize = UInt64((try? url.resourceValues(forKeys: [.fileSizeKey]))?.fileSize ?? 0)
        if maxData > 0 && fileSize > maxData {
            // Highlight only the first bytes, without copying the whole file.
            guard let handle = try? FileHandle(forReadingFrom: url) else {
                return ShellTask.TaskResult(output: Data(), error: Data("Unable to read the file.".utf8), exitCode: 1)
            }
            var data = handle.readSome(upToCount: Int(maxData))
            try? handle.close()
            data = data.trimmingIncompleteUTF8Suffix()
            let comment = truncationComment(forLanguage: lang)
            data.append(Data("\n\n\(comment.start) Output truncated: the file (\(fileSize) bytes) exceed the \(maxData) bytes limit. \(comment.end)\n\n".utf8))
            
            let u = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("colorize-" + UUID().uuidString)
            try data.write(to: u)
            temporaryInput = u
            input = u
            try? "Truncate data to \(maxData) bytes.".appendLine(to: logFile)
        }
        
        var env = colorize.env
        env["targetHL"] = url.path
        
        let extra = colorize.arguments.joined(separator: "•").components(separatedBy: "•").filter({ !$0.isEmpty })
        let run = { (lang: String) throws -> ShellTask.TaskResult in
            let arguments = ["-T", url.path, "--syntax=\(lang)", "--quiet", "--include-style", "--encoding=\(colorize.env["textEncoding"] ?? "UTF-8")"] + extra + ["--validate-input", "-i", input.path]
            try? "Executing \(colorize.highlight) \(arguments.joined(separator: " "))".appendLine(to: logFile)
            return try ShellTask.runTask(command: colorize.highlight, arguments: arguments, env: env)
        }
        
        let result = try run(lang)
        guard result.exitCode != 0, lang != "txt" else {
            return result
        }
        try? "First try failed (\(result.exitCode)): \(result.errorOutput() ?? ""), second try with txt language…".appendLine(to: logFile)
        return try run("txt")
    }
    
    /// Comment delimiters used for the truncation notice (same table as colorize.sh).
    class func truncationComment(forLanguage lang: String) -> (start: String, end: String) {
        let styles: [(start: String, end: String, langs: String)] = [
            ("\"", "", "abap4 abp abc express exp vimscript vim vimrc"),
            ("(* ", " *)", "abnf ascend a4c delphi pas dpr ebnf ebnf2 innosetup iss lotos mod2 mod def mod3 m3 i3 oberon ooc ocaml ml mli polygen grm tex sty cls znn"),
            ("//", "", "actionscript as ballerina bal bcpl biferno bfr bison y bnf c c++ cpp cxx cc h hh hxx hpp cu ceylon chpl clean icl clipper coldfusion cfc cfm csharp cs d dart dylan fame frink fsharp fs fsx fx go graphviz dot haxe hx hugo hug idl interlis ili java groovy grv jenkinsfile gradle js json kotlin kt less lindenscript lsl luban lbn maple mpl maya mel modelica mo nbc nemerle n nxc objc m os php php3 php4 php5 php6 pike pmod pov pure qml rpg rs sas scad scilab sci sce scss small sma solidity sol squirrel nut styl swift ts ttcn3 vala verilog v whiley yang"),
            ("--", "", "ada adb ads a gnad agda alan i applescript eiffel e se euphoria ex exw wxu ew eu haskell hs lua ms mssql netrexx nrx oorexx pl1 ff fp pp rpp sf sp spb spp sps wp wf wpp wps wpb bdy spe rexx rex the rx snmp mib smisql sybase tsql vhd"),
            ("#", "", "algol alg ampl dat run amtrix s4 s4t s4h hnd t4 awk bms boo cmake conf anacrontab crk crystal cr cs_block_regex docker dockerfile dts dtsi elixir exs fish fstab gdb gdscript gd hcl httpd icon icn informix 4gl julia jl ldif limbo b make mak mk makefile meson n3 ttl nt nasal nas nginx nim octave perl pl cgi pm plx plex po ps1 psl pyrex pyx python py q qmake pro qu r rnc ruby rb rjs gemfile rakefile s sh bash zsh ebuild eclass spec tcl wish itcl tcsh terraform toml yaml yml csh ksh"),
            (";", "", "arc aspect was wud assembler asm a51 29k 68s 68x x86 autohotkey ahk autoit au3 blitzbasic bb clojure clj clp edn exapunks exa fasm inc felix flx idlang ini doxyfile desktop kdev3 jasmin j lisp cl clisp el lsp sbcl scom fas scm msl nbs nsis nsi nsh paradox sc purebasic pb pbi pbf rebol"),
            ("rem", "", "arm bat cmd vb bas basic bi vbs"),
            ("////", "////", "asciidoc"),
            ("<!--", "-->", "asp aspx ashx ascx html xhtml twig jinja mxml slim svg xml sgm sgml nrm ent hdr hub dtd glade wml vxml tld csproj xsl ecf jnlp xsd resx xib storyboard"),
            ("'", "", "avenue clearbasic cb gambas class lotus ls"),
            ("%", "", "bibtex bib erlang hrl erl inc_luatex logtalk lgt matlab mercury oz ps"),
            ("!", "", "charmm inp fortran90 f95 f90"),
            ("/*", "*/", "chill chl css io pony spn"),
            ("*", "", "cobol cob cbl"),
            ("###", "###", "coffee"),
            ("---", "", "diff patch"),
            ("c.", "", "fortran77 f for ftn"),
            ("<%--", "--%>", "jsp"),
            ("\\", "", "miranda"),
            ("\"", "\"", "smalltalk st gst sq"),
            ("*", "", "snobol sno"),
        ]
        for style in styles where style.langs.split(separator: " ").contains(Substring(lang)) {
            return (start: style.start, end: style.end)
        }
        return (start: "", end: "")
    }
}

extension FileHandle {
    /// Read up to `count` bytes, returning an empty data on error.
    func readSome(upToCount count: Int) -> Data {
        return (try? self.read(upToCount: count)) ?? Data()
    }
}

extension Data {
    /// Drop a UTF-8 sequence cut at the end of the data.
    func trimmingIncompleteUTF8Suffix() -> Data {
        guard !isEmpty else {
            return self
        }
        var i = endIndex - 1
        while i > startIndex && (self[i] & 0xC0) == 0x80 && endIndex - i < 4 {
            i -= 1
        }
        let lead = self[i]
        let expected: Int
        if lead & 0x80 == 0 {
            expected = 1
        } else if lead & 0xE0 == 0xC0 {
            expected = 2
        } else if lead & 0xF0 == 0xE0 {
            expected = 3
        } else if lead & 0xF8 == 0xF0 {
            expected = 4
        } else {
            return self
        }
        return endIndex - i < expected ? self[startIndex ..< i] : self
    }
}
