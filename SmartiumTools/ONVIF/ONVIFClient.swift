//
//  ONVIFClient.swift
//  SmartiumTools
//
//  Cliente ONVIF mínimo para o Mac: descobre o serviço de PTZ e o perfil de
//  mídia da câmera e manda ContinuousMove/Stop (SOAP 1.2). Sem digest: usa
//  login básico opcional.
//

#if SMARTIUM_APP && os(macOS)

import Foundation
#if canImport(FoundationXML)
import FoundationXML
#endif

nonisolated enum ONVIFError: LocalizedError {
    case invalidURL
    case http(Int)
    case noPTZ
    case noProfile
    case malformedResponse

    var errorDescription: String? {
        switch self {
        case .invalidURL: "Endereço da câmera inválido."
        case .http(let code) where code == 401: "A câmera pediu login (HTTP 401)."
        case .http(let code): "A câmera respondeu HTTP \(code)."
        case .noPTZ: "Esta câmera não informou o serviço de PTZ."
        case .noProfile: "A câmera não informou um perfil de mídia."
        case .malformedResponse: "Resposta ONVIF fora do esperado."
        }
    }
}

nonisolated struct ONVIFSession: Sendable {
    let profileToken: String
    /// nil quando a câmera não expõe PTZ; o snapshot continua valendo.
    let ptzHost: String?
}

actor ONVIFClient {
    private let deviceXAddr: URL
    private let session: URLSession
    private var authorization: String?
    private var ptzXAddr: URL?
    private var mediaXAddr: URL?
    private var profileToken: String?
    private var snapshotURI: URL?
    private var ptzNamespace = "http://www.onvif.org/ver20/ptz/wsdl"
    private var canTryLegacyPTZ = true

    init(deviceXAddr: URL) {
        self.deviceXAddr = deviceXAddr
        let configuration = URLSessionConfiguration.ephemeral
        configuration.timeoutIntervalForRequest = 6
        configuration.timeoutIntervalForResource = 10
        session = URLSession(configuration: configuration)
    }

    // MARK: Preparo

    /// Lê as capacidades, escolhe o primeiro perfil de mídia e confirma o PTZ.
    func prepare(username: String, password: String) async throws -> ONVIFSession {
        if !username.isEmpty || !password.isEmpty {
            authorization = "Basic " + Data("\(username):\(password)".utf8).base64EncodedString()
        } else {
            authorization = nil
        }

        var capabilitiesLoaded = false
        if let capabilities = try? await post(
            to: deviceXAddr,
            action: "http://www.onvif.org/ver10/device/wsdl/GetCapabilities",
            body: #"<GetCapabilities xmlns="http://www.onvif.org/ver10/device/wsdl"><Category>All</Category></GetCapabilities>"#
        ) {
            capabilitiesLoaded = true
            let document = xml(capabilities)
            ptzXAddr = url(
                in: document,
                xpath: "//*[local-name()='Capabilities']/*[local-name()='PTZ']/*[local-name()='XAddr']"
            )
            mediaXAddr = url(
                in: document,
                xpath: "//*[local-name()='Capabilities']/*[local-name()='Media']/*[local-name()='XAddr']"
            )
        }

        if mediaXAddr == nil { mediaXAddr = derivedService("media_service") }
        // Só chuta o caminho padrão do PTZ se a câmera não respondeu as
        // capacidades; quando respondeu e não listou PTZ, ela não tem PTZ.
        if ptzXAddr == nil, !capabilitiesLoaded { ptzXAddr = derivedService("ptz_service") }

        guard let mediaXAddr else { throw ONVIFError.invalidURL }
        let profilesData = try await post(
            to: mediaXAddr,
            action: "http://www.onvif.org/ver10/media/wsdl/GetProfiles",
            body: #"<GetProfiles xmlns="http://www.onvif.org/ver10/media/wsdl"/>"#
        )
        let profiles = xml(profilesData)
        let profile = (try? profiles.nodes(forXPath: "//*[local-name()='Profiles']"))?.first as? XMLElement
        guard let token = profile?.attribute(forName: "token")?.stringValue, !token.isEmpty else {
            throw ONVIFError.noProfile
        }
        profileToken = token

        return ONVIFSession(
            profileToken: token,
            ptzHost: ptzXAddr.map { $0.host ?? $0.absoluteString }
        )
    }

    // MARK: Snapshot

    /// Baixa um quadro JPEG pelo `GetSnapshotUri` da câmera (preview barato,
    /// sem abrir RTSP).
    func snapshot() async throws -> Data {
        guard let profileToken else { throw ONVIFError.noProfile }
        if snapshotURI == nil {
            guard let mediaXAddr else { throw ONVIFError.invalidURL }
            let body = """
            <GetSnapshotUri xmlns="http://www.onvif.org/ver10/media/wsdl">
              <ProfileToken>\(profileToken)</ProfileToken>
            </GetSnapshotUri>
            """
            let data = try await post(
                to: mediaXAddr,
                action: "http://www.onvif.org/ver10/media/wsdl/GetSnapshotUri",
                body: body
            )
            let document = xml(data)
            if let value = (try? document.nodes(forXPath: "//*[local-name()='Uri']"))?.first?.stringValue,
               let url = URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines)) {
                snapshotURI = url
            }
        }
        guard let snapshotURI else { throw ONVIFError.malformedResponse }

        var request = URLRequest(url: snapshotURI)
        if let authorization {
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
        }
        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ONVIFError.malformedResponse }
        guard (200..<300).contains(http.statusCode) else { throw ONVIFError.http(http.statusCode) }
        return data
    }

    // MARK: Movimento

    /// `pan`/`tilt` em -1...1; `speed` em 0...100 vira a fração da velocidade
    /// máxima do PTZ (0,5 é o teto comum das câmeras ONVIF).
    func continuousMove(pan: Double, tilt: Double, speed: Double) async throws {
        guard let profileToken else { throw ONVIFError.noProfile }
        let magnitude = max(0.02, min(1, speed / 100)) * 0.5
        let x = max(-1, min(1, pan)) * magnitude
        let y = max(-1, min(1, tilt)) * magnitude

        let body = """
        <ContinuousMove xmlns="\(ptzNamespace)">
          <ProfileToken>\(profileToken)</ProfileToken>
          <Velocity>
            <PanTilt xmlns="http://www.onvif.org/ver10/schema" x="\(number(x))" y="\(number(y))"/>
          </Velocity>
        </ContinuousMove>
        """

        do {
            try await moveCommand(body: body, name: "ContinuousMove")
        } catch {
            guard canTryLegacyPTZ, ptzNamespace.contains("ver20") else { throw error }
            canTryLegacyPTZ = false
            ptzNamespace = "http://www.onvif.org/ver10/ptz/wsdl"
            try await moveCommand(body: body, name: "ContinuousMove")
        }
    }

    func stop() async {
        guard let profileToken else { return }
        let body = """
        <Stop xmlns="\(ptzNamespace)">
          <ProfileToken>\(profileToken)</ProfileToken>
          <PanTilt>true</PanTilt>
          <Zoom>false</Zoom>
        </Stop>
        """
        _ = try? await moveCommand(body: body, name: "Stop")
    }

    private func moveCommand(body: String, name: String) async throws {
        guard let ptzXAddr else { throw ONVIFError.noPTZ }
        _ = try await post(to: ptzXAddr, action: "\(ptzNamespace)/\(name)", body: body)
    }

    // MARK: HTTP/SOAP

    private func post(to url: URL, action: String, body: String) async throws -> Data {
        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.setValue(
            "application/soap+xml; charset=utf-8; action=\"\(action)\"",
            forHTTPHeaderField: "Content-Type"
        )
        request.setValue("\"\(action)\"", forHTTPHeaderField: "SOAPAction")
        if let authorization {
            request.setValue(authorization, forHTTPHeaderField: "Authorization")
        }
        request.httpBody = """
        <?xml version="1.0" encoding="UTF-8"?>
        <s:Envelope xmlns:s="http://www.w3.org/2003/05/soap-envelope">
          <s:Body>\(body)</s:Body>
        </s:Envelope>
        """.data(using: .utf8)

        let (data, response) = try await session.data(for: request)
        guard let http = response as? HTTPURLResponse else { throw ONVIFError.malformedResponse }
        guard (200..<300).contains(http.statusCode) else { throw ONVIFError.http(http.statusCode) }
        return data
    }

    private func xml(_ data: Data) -> XMLDocument {
        (try? XMLDocument(data: data, options: [])) ?? XMLDocument()
    }

    private func url(in document: XMLDocument, xpath: String) -> URL? {
        guard let value = (try? document.nodes(forXPath: xpath))?.first?.stringValue else { return nil }
        return URL(string: value.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// `.../onvif/device_service` → `.../onvif/ptz_service`.
    private func derivedService(_ name: String) -> URL? {
        guard var components = URLComponents(url: deviceXAddr, resolvingAgainstBaseURL: false) else { return nil }
        var parts = components.path.split(separator: "/").map(String.init)
        if let last = parts.last, last.contains("device") {
            parts[parts.count - 1] = name
        } else {
            parts.append(name)
        }
        components.path = "/" + parts.joined(separator: "/")
        return components.url
    }

    private func number(_ value: Double) -> String {
        String(format: "%.3f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}

#endif
