//
//  ONVIFServer.swift
//  SmartiumTools
//
//  O Mac como dispositivo ONVIF de entrada: recebe PTZ (pan, tilt e
//  velocidade) por SOAP e repassa ao gimbal por Bluetooth. Sem câmera,
//  sem snapshot e sem comando de saída para a rede.
//

#if SMARTIUM_APP && os(macOS)

import Darwin
import Foundation
import Network
#if canImport(FoundationXML)
import FoundationXML
#endif

// MARK: - Comando

nonisolated struct PTZCommand: Sendable, Equatable {
    enum Kind: String, Sendable {
        case absolute
        case stop
    }

    var kind: Kind
    /// Posição normalizada -1...1 (pan) e -1...1 (tilt).
    var pan: Double
    var tilt: Double
    /// 0...1.
    var speed: Double

    static let stopped = PTZCommand(kind: .stop, pan: 0, tilt: 0, speed: 0)
}

// MARK: - HTTP/SOAP

/// Servidor HTTP mínimo (SOAP 1.2) que expõe Device, Media e PTZ.
nonisolated final class ONVIFServer: @unchecked Sendable {
    var onCommand: (@Sendable (PTZCommand) -> Void)?
    /// running, endereço do device service, erro.
    var onState: (@Sendable (Bool, String?, String?) -> Void)?

    private let queue = DispatchQueue(label: "dev.smartium.onvif.server")
    private var listener: NWListener?
    private var motionTimer: DispatchSourceTimer?
    private var velocity = (x: 0.0, y: 0.0)
    private var target = (x: 0.0, y: 0.0)

    private let port: UInt16
    private let panRange = 180.0
    private let tiltRange = 90.0
    private let maxPanDegreesPerSecond = 15.0
    private let maxTiltDegreesPerSecond = 15.0

    private lazy var discovery = ONVIFDiscoveryResponder(queue: queue) { [weak self] in
        self?.baseURL() ?? "http://localhost:8080"
    }

    init(port: UInt16 = 8080) {
        self.port = port
    }

    // MARK: Ciclo de vida

    func start() {
        queue.async { [weak self] in
            guard let self, self.listener == nil else { return }
            do {
                let parameters = NWParameters.tcp
                parameters.allowLocalEndpointReuse = true
                let listener = try NWListener(
                    using: parameters,
                    on: NWEndpoint.Port(rawValue: self.port)!
                )
                listener.newConnectionHandler = { [weak self] connection in
                    self?.accept(connection)
                }
                listener.stateUpdateHandler = { [weak self] state in
                    guard let self else { return }
                    switch state {
                    case .ready:
                        let host = localIPv4() ?? "localhost"
                        self.onState?(true, "http://\(host):\(self.port)/onvif/device_service", nil)
                        self.discovery.start()
                    case .failed(let error):
                        self.onState?(false, nil, error.localizedDescription)
                    case .cancelled:
                        self.onState?(false, nil, nil)
                    default:
                        break
                    }
                }
                listener.start(queue: self.queue)
                self.listener = listener
            } catch {
                self.onState?(false, nil, error.localizedDescription)
            }
        }
    }

    /// Adota a posição atual do gimbal como ponto de partida dos movimentos
    /// contínuos (senão o primeiro comando puxaria para o centro).
    func adopt(pan: Double, tilt: Double) {
        queue.async { [weak self] in
            guard let self else { return }
            self.target = (
                min(1, max(-1, pan / self.panRange)),
                min(1, max(-1, tilt / self.tiltRange))
            )
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.stopMotion()
            self.discovery.stop()
            self.listener?.cancel()
            self.listener = nil
            self.onState?(false, nil, nil)
        }
    }

    // MARK: Conexões

    private func accept(_ connection: NWConnection) {
        connection.start(queue: queue)
        receive(connection, buffer: Data())
    }

    private func receive(_ connection: NWConnection, buffer: Data) {
        connection.receive(minimumIncompleteLength: 1, maximumLength: 64 * 1024) {
            [weak self] data, _, isComplete, error in
            guard let self else { return }
            var buffer = buffer
            if let data { buffer.append(data) }

            if let request = HTTPRequest.parse(buffer) {
                let body = self.response(for: request)
                self.respond(connection, body: body)
                return
            }
            if isComplete || error != nil || buffer.count > 1_000_000 {
                connection.cancel()
                return
            }
            self.receive(connection, buffer: buffer)
        }
    }

    private func respond(_ connection: NWConnection, body: String) {
        let payload = Data(body.utf8)
        let header = "HTTP/1.1 200 OK\r\n"
            + "Content-Type: application/soap+xml; charset=utf-8\r\n"
            + "Content-Length: \(payload.count)\r\n"
            + "Connection: close\r\n\r\n"
        var data = Data(header.utf8)
        data.append(payload)
        connection.send(content: data, completion: .contentProcessed { _ in
            connection.cancel()
        })
    }

    // MARK: SOAP

    private func response(for request: HTTPRequest) -> String {
        let action = soapAction(from: request)
        let name = action.split(separator: "/").last.map(String.init) ?? action

        switch name {
        case "GetCapabilities": return capabilities()
        case "GetServices": return services()
        case "GetServiceCapabilities": return serviceCapabilities(path: request.path)
        case "GetDeviceInformation": return deviceInformation()
        case "GetSystemDateAndTime": return systemDateAndTime()
        case "GetScopes": return scopes()
        case "GetHostname": return hostname()
        case "GetNetworkInterfaces": return networkInterfaces()
        case "GetProfiles": return profiles()
        case "GetVideoSources": return videoSources()
        case "GetVideoSourceConfigurations": return videoSourceConfigurations()
        case "GetVideoEncoderConfigurations": return videoEncoderConfigurations()
        case "GetNodes": return nodes()
        case "GetNode": return node()
        case "GetConfigurations", "GetCompatibleConfigurations": return configurations()
        case "GetConfiguration": return configuration()
        case "GetPresets": return envelope("<tptz:GetPresetsResponse xmlns:tptz=\"http://www.onvif.org/ver20/ptz/wsdl\"/>")
        case "GetConfigurationOptions":
            return configurationOptions()
        case "GetStatus":
            return status()
        case "ContinuousMove", "AbsoluteMove", "RelativeMove":
            applyMove(name: name, body: request.body)
            return envelope("<tptz:\(name)Response xmlns:tptz=\"http://www.onvif.org/ver20/ptz/wsdl\"/>")
        case "Stop":
            stopMotion()
            onCommand?(.stopped)
            return envelope("<tptz:StopResponse xmlns:tptz=\"http://www.onvif.org/ver20/ptz/wsdl\"/>")
        default:
            return envelope("<tptz:GetStatusResponse xmlns:tptz=\"http://www.onvif.org/ver20/ptz/wsdl\"/>")
        }
    }

    private func soapAction(from request: HTTPRequest) -> String {
        if let header = request.headers["soapaction"], !header.isEmpty {
            return header.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
        }
        if let contentType = request.headers["content-type"],
           let range = contentType.range(of: "action=\"") {
            let rest = contentType[range.upperBound...]
            if let end = rest.firstIndex(of: "\"") {
                return String(rest[..<end])
            }
        }
        // Fallback: primeiro elemento dentro do Body.
        if let document = try? XMLDocument(xmlString: request.body, options: []),
           let node = (try? document.nodes(forXPath: "//*[local-name()='Body']/*"))?.first {
            return node.localName ?? node.name ?? ""
        }
        return ""
    }

    private func envelope(_ body: String) -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <s:Envelope xmlns:s="http://www.w3.org/2003/05/soap-envelope" \
        xmlns:tds="http://www.onvif.org/ver10/device/wsdl" \
        xmlns:trt="http://www.onvif.org/ver10/media/wsdl" \
        xmlns:tt="http://www.onvif.org/ver10/schema">
          <s:Body>\(body)</s:Body>
        </s:Envelope>
        """
    }

    private func baseURL() -> String {
        "http://\(localIPv4() ?? "localhost"):\(port)"
    }

    private func capabilities() -> String {
        let base = baseURL()
        return envelope("""
        <tds:GetCapabilitiesResponse><tds:Capabilities>
          <tt:Device><tt:XAddr>\(base)/onvif/device_service</tt:XAddr></tt:Device>
          <tt:Media><tt:XAddr>\(base)/onvif/media_service</tt:XAddr></tt:Media>
          <tt:PTZ><tt:XAddr>\(base)/onvif/ptz_service</tt:XAddr></tt:PTZ>
        </tds:Capabilities></tds:GetCapabilitiesResponse>
        """)
    }

    private func services() -> String {
        let base = baseURL()
        return envelope("""
        <tds:GetServicesResponse>
          <tds:Service><tds:Namespace>http://www.onvif.org/ver10/device/wsdl</tds:Namespace><tds:XAddr>\(base)/onvif/device_service</tds:XAddr><tds:Version><tt:Major>2</tt:Major><tt:Minor>0</tt:Minor></tds:Version></tds:Service>
          <tds:Service><tds:Namespace>http://www.onvif.org/ver10/media/wsdl</tds:Namespace><tds:XAddr>\(base)/onvif/media_service</tds:XAddr><tds:Version><tt:Major>2</tt:Major><tt:Minor>0</tt:Minor></tds:Version></tds:Service>
          <tds:Service><tds:Namespace>http://www.onvif.org/ver20/ptz/wsdl</tds:Namespace><tds:XAddr>\(base)/onvif/ptz_service</tds:XAddr><tds:Version><tt:Major>2</tt:Major><tt:Minor>0</tt:Minor></tds:Version></tds:Service>
        </tds:GetServicesResponse>
        """)
    }

    private func deviceInformation() -> String {
        envelope("""
        <tds:GetDeviceInformationResponse>
          <tds:Manufacturer>Smartium</tds:Manufacturer>
          <tds:Model>STools Gimbal</tds:Model>
          <tds:FirmwareVersion>1.0</tds:FirmwareVersion>
          <tds:SerialNumber>STG-001</tds:SerialNumber>
          <tds:HardwareId>gimbal</tds:HardwareId>
        </tds:GetDeviceInformationResponse>
        """)
    }

    private func profiles() -> String {
        envelope("""
        <trt:GetProfilesResponse>
          <trt:Profiles token="gimbal" fixed="true">
            <tt:Name>Gimbal</tt:Name>
            <tt:VideoSourceConfiguration token="vsc">
              <tt:Name>Video</tt:Name><tt:UseCount>1</tt:UseCount><tt:SourceToken>vs</tt:SourceToken>
            </tt:VideoSourceConfiguration>
            <tt:VideoEncoderConfiguration token="vec">
              <tt:Name>JPEG</tt:Name><tt:UseCount>1</tt:UseCount><tt:Encoding>JPEG</tt:Encoding>
              <tt:Resolution><tt:Width>1920</tt:Width><tt:Height>1080</tt:Height></tt:Resolution>
              <tt:Quality>5</tt:Quality>
            </tt:VideoEncoderConfiguration>
            <tt:PTZConfiguration token="ptz">
              <tt:Name>PTZ</tt:Name><tt:UseCount>1</tt:UseCount><tt:NodeToken>gimbal-node</tt:NodeToken>
              <tt:DefaultContinuousPanTiltVelocitySpace>http://www.onvif.org/ver10/tptz/PanTiltSpaces/VelocityGenericSpace</tt:DefaultContinuousPanTiltVelocitySpace>
            </tt:PTZConfiguration>
          </trt:Profiles>
        </trt:GetProfilesResponse>
        """)
    }

    private func videoSources() -> String {
        envelope("""
        <trt:GetVideoSourcesResponse>
          <trt:VideoSources token="vs">
            <tt:Framerate>25</tt:Framerate>
            <tt:Resolution><tt:Width>1920</tt:Width><tt:Height>1080</tt:Height></tt:Resolution>
          </trt:VideoSources>
        </trt:GetVideoSourcesResponse>
        """)
    }

    private func configurationOptions() -> String {
        envelope("""
        <tptz:GetConfigurationOptionsResponse xmlns:tptz="http://www.onvif.org/ver20/ptz/wsdl">
          <tptz:PTZConfigurationOptions><tt:Spaces>
            <tt:ContinuousPanTiltVelocitySpace>
              <tt:URI>http://www.onvif.org/ver10/tptz/PanTiltSpaces/VelocityGenericSpace</tt:URI>
              <tt:XRange><tt:Min>-1</tt:Min><tt:Max>1</tt:Max></tt:XRange>
              <tt:YRange><tt:Min>-1</tt:Min><tt:Max>1</tt:Max></tt:YRange>
            </tt:ContinuousPanTiltVelocitySpace>
          </tt:Spaces></tptz:PTZConfigurationOptions>
        </tptz:GetConfigurationOptionsResponse>
        """)
    }

    private func status() -> String {
        let moving = motionTimer != nil
        return envelope("""
        <tptz:GetStatusResponse xmlns:tptz="http://www.onvif.org/ver20/ptz/wsdl">
          <tptz:PTZStatus>
            <tt:Position><tt:PanTilt x="\(number(target.x))" y="\(number(target.y))"/></tt:Position>
            <tt:MoveStatus><tt:PanTilt>\(moving ? "MOVING" : "IDLE")</tt:PanTilt><tt:Zoom>IDLE</tt:Zoom></tt:MoveStatus>
            <tt:UtcTime>\(ISO8601DateFormatter().string(from: Date()))</tt:UtcTime>
          </tptz:PTZStatus>
        </tptz:GetStatusResponse>
        """)
    }

    // MARK: Compatibilidade (controladores reais)

    private func serviceCapabilities(path: String) -> String {
        if path.contains("ptz") {
            return envelope("<tptz:GetServiceCapabilitiesResponse xmlns:tptz=\"http://www.onvif.org/ver20/ptz/wsdl\"><tptz:Capabilities MaxPresets=\"0\"/></tptz:GetServiceCapabilitiesResponse>")
        }
        if path.contains("media") {
            return envelope("<trt:GetServiceCapabilitiesResponse><trt:Capabilities SnapshotUri=\"false\" Rotation=\"false\" VideoSourceMode=\"false\" OSD=\"false\"/></trt:GetServiceCapabilitiesResponse>")
        }
        return envelope("<tds:GetServiceCapabilitiesResponse><tds:Capabilities NetworkInterfaces=\"true\" DiscoveryResolve=\"true\" SystemDateAndTime=\"true\"/></tds:GetServiceCapabilitiesResponse>")
    }

    private func systemDateAndTime() -> String {
        let now = Date()
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(secondsFromGMT: 0)!
        let u = utc.dateComponents([.year, .month, .day, .hour, .minute, .second], from: now)
        let l = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: now)

        func dateTime(_ c: DateComponents) -> String {
            """
            <tt:Time><tt:Hour>\(c.hour ?? 0)</tt:Hour><tt:Minute>\(c.minute ?? 0)</tt:Minute><tt:Second>\(c.second ?? 0)</tt:Second></tt:Time>
            <tt:Date><tt:Year>\(c.year ?? 2026)</tt:Year><tt:Month>\(c.month ?? 1)</tt:Month><tt:Day>\(c.day ?? 1)</tt:Day></tt:Date>
            """
        }

        return envelope("""
        <tds:GetSystemDateAndTimeResponse><tds:SystemDateAndTime>
          <tt:DateTimeType>Manual</tt:DateTimeType>
          <tt:DaylightSavings>false</tt:DaylightSavings>
          <tt:UTCDateTime>\(dateTime(u))</tt:UTCDateTime>
          <tt:LocalDateTime>\(dateTime(l))</tt:LocalDateTime>
        </tds:SystemDateAndTime></tds:GetSystemDateAndTimeResponse>
        """)
    }

    private func scopes() -> String {
        envelope("""
        <tds:GetScopesResponse>
          <tds:Scopes><tt:ScopeDef>Fixed</tt:ScopeDef><tt:ScopeItem>onvif://www.onvif.org/name/STools%20Gimbal</tt:ScopeItem></tds:Scopes>
          <tds:Scopes><tt:ScopeDef>Fixed</tt:ScopeDef><tt:ScopeItem>onvif://www.onvif.org/hardware/STools</tt:ScopeItem></tds:Scopes>
        </tds:GetScopesResponse>
        """)
    }

    private func hostname() -> String {
        envelope("<tds:GetHostnameResponse><tds:HostnameInformation><tt:Name>stools-gimbal</tt:Name></tds:HostnameInformation></tds:GetHostnameResponse>")
    }

    private func networkInterfaces() -> String {
        let ip = localIPv4() ?? "127.0.0.1"
        return envelope("""
        <tds:GetNetworkInterfacesResponse>
          <tds:NetworkInterfaces token="eth0">
            <tt:Enabled>true</tt:Enabled>
            <tt:Info><tt:Name>eth0</tt:Name></tt:Info>
            <tt:IPv4>
              <tt:Enabled>true</tt:Enabled>
              <tt:Config><tt:Manual><tt:Address>\(ip)</tt:Address><tt:PrefixLength>24</tt:PrefixLength></tt:Manual></tt:Config>
            </tt:IPv4>
          </tds:NetworkInterfaces>
        </tds:GetNetworkInterfacesResponse>
        """)
    }

    private func ptzSpaces() -> String {
        """
        <tt:SupportedPTZSpaces>
          <tt:AbsolutePanTiltPositionSpace><tt:URI>http://www.onvif.org/ver10/tptz/PanTiltSpaces/PositionGenericSpace</tt:URI><tt:XRange><tt:Min>-1</tt:Min><tt:Max>1</tt:Max></tt:XRange><tt:YRange><tt:Min>-1</tt:Min><tt:Max>1</tt:Max></tt:YRange></tt:AbsolutePanTiltPositionSpace>
          <tt:RelativePanTiltTranslationSpace><tt:URI>http://www.onvif.org/ver10/tptz/PanTiltSpaces/TranslationGenericSpace</tt:URI><tt:XRange><tt:Min>-1</tt:Min><tt:Max>1</tt:Max></tt:XRange><tt:YRange><tt:Min>-1</tt:Min><tt:Max>1</tt:Max></tt:YRange></tt:RelativePanTiltTranslationSpace>
          <tt:ContinuousPanTiltVelocitySpace><tt:URI>http://www.onvif.org/ver10/tptz/PanTiltSpaces/VelocityGenericSpace</tt:URI><tt:XRange><tt:Min>-1</tt:Min><tt:Max>1</tt:Max></tt:XRange><tt:YRange><tt:Min>-1</tt:Min><tt:Max>1</tt:Max></tt:YRange></tt:ContinuousPanTiltVelocitySpace>
        </tt:SupportedPTZSpaces>
        """
    }

    private func nodeXML() -> String {
        """
        <tptz:PTZNode token="gimbal-node" FixedHomePosition="false">
          <tt:Name>Gimbal SLF-10</tt:Name>
          <tt:SupportedPTZSpaces>\(ptzSpaces())</tt:SupportedPTZSpaces>
        </tptz:PTZNode>
        """
    }

    private func nodes() -> String {
        envelope("<tptz:GetNodesResponse xmlns:tptz=\"http://www.onvif.org/ver20/ptz/wsdl\">\(nodeXML())</tptz:GetNodesResponse>")
    }

    private func node() -> String {
        envelope("<tptz:GetNodeResponse xmlns:tptz=\"http://www.onvif.org/ver20/ptz/wsdl\">\(nodeXML())</tptz:GetNodeResponse>")
    }

    private func configurationXML() -> String {
        """
        <tptz:PTZConfiguration token="ptz">
          <tt:Name>PTZ</tt:Name><tt:UseCount>1</tt:UseCount><tt:NodeToken>gimbal-node</tt:NodeToken>
          <tt:DefaultAbsolutePantTiltPositionSpace>http://www.onvif.org/ver10/tptz/PanTiltSpaces/PositionGenericSpace</tt:DefaultAbsolutePantTiltPositionSpace>
          <tt:DefaultRelativePantTiltTranslationSpace>http://www.onvif.org/ver10/tptz/PanTiltSpaces/TranslationGenericSpace</tt:DefaultRelativePantTiltTranslationSpace>
          <tt:DefaultContinuousPantTiltVelocitySpace>http://www.onvif.org/ver10/tptz/PanTiltSpaces/VelocityGenericSpace</tt:DefaultContinuousPantTiltVelocitySpace>
        </tptz:PTZConfiguration>
        """
    }

    private func configurations() -> String {
        envelope("<tptz:GetConfigurationsResponse xmlns:tptz=\"http://www.onvif.org/ver20/ptz/wsdl\">\(configurationXML())</tptz:GetConfigurationsResponse>")
    }

    private func configuration() -> String {
        envelope("<tptz:GetConfigurationResponse xmlns:tptz=\"http://www.onvif.org/ver20/ptz/wsdl\">\(configurationXML())</tptz:GetConfigurationResponse>")
    }

    private func videoSourceConfigurations() -> String {
        envelope("""
        <trt:GetVideoSourceConfigurationsResponse>
          <trt:Configurations token="vsc"><tt:Name>Video</tt:Name><tt:UseCount>1</tt:UseCount><tt:SourceToken>vs</tt:SourceToken></trt:Configurations>
        </trt:GetVideoSourceConfigurationsResponse>
        """)
    }

    private func videoEncoderConfigurations() -> String {
        envelope("""
        <trt:GetVideoEncoderConfigurationsResponse>
          <trt:Configurations token="vec"><tt:Name>JPEG</tt:Name><tt:UseCount>1</tt:UseCount><tt:Encoding>JPEG</tt:Encoding><tt:Resolution><tt:Width>1920</tt:Width><tt:Height>1080</tt:Height></tt:Resolution><tt:Quality>5</tt:Quality></trt:Configurations>
        </trt:GetVideoEncoderConfigurationsResponse>
        """)
    }

    // MARK: Movimento

    private func applyMove(name: String, body: String) {
        guard let document = try? XMLDocument(xmlString: body, options: []) else { return }

        switch name {
        case "ContinuousMove":
            let velocity = panTilt(in: document, element: "Velocity") ?? (0, 0)
            self.velocity = velocity
            startMotion()
        case "AbsoluteMove":
            let position = panTilt(in: document, element: "Position") ?? (0, 0)
            let speed = speed(in: document)
            stopMotion(keepTarget: true)
            target = (clamp(position.0, -1, 1), clamp(position.1, -1, 1))
            onCommand?(PTZCommand(kind: .absolute, pan: target.x, tilt: target.y, speed: speed))
        case "RelativeMove":
            let translation = panTilt(in: document, element: "Translation") ?? (0, 0)
            let speed = speed(in: document)
            stopMotion(keepTarget: true)
            target = (
                clamp(target.x + translation.0, -1, 1),
                clamp(target.y + translation.1, -1, 1)
            )
            onCommand?(PTZCommand(kind: .absolute, pan: target.x, tilt: target.y, speed: speed))
        default:
            break
        }
    }

    private func startMotion() {
        motionTimer?.cancel()
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now(), repeating: .milliseconds(100))
        timer.setEventHandler { [weak self] in
            guard let self else { return }
            let dt = 0.1
            self.target.x = clamp(
                self.target.x + self.velocity.x * (self.maxPanDegreesPerSecond / self.panRange) * dt,
                -1, 1
            )
            self.target.y = clamp(
                self.target.y + self.velocity.y * (self.maxTiltDegreesPerSecond / self.tiltRange) * dt,
                -1, 1
            )
            let speed = max(abs(self.velocity.x), abs(self.velocity.y))
            self.onCommand?(PTZCommand(
                kind: .absolute,
                pan: self.target.x,
                tilt: self.target.y,
                speed: speed
            ))
        }
        timer.resume()
        motionTimer = timer
    }

    private func stopMotion(keepTarget: Bool = true) {
        motionTimer?.cancel()
        motionTimer = nil
        velocity = (0, 0)
    }

    private func panTilt(in document: XMLDocument, element: String) -> (Double, Double)? {
        let xpath = "//*[local-name()='\(element)']/*[local-name()='PanTilt']"
        guard let node = (try? document.nodes(forXPath: xpath))?.first as? XMLElement else { return nil }
        let x = node.attribute(forName: "x")?.stringValue.flatMap(Double.init) ?? 0
        let y = node.attribute(forName: "y")?.stringValue.flatMap(Double.init) ?? 0
        return (x, y)
    }

    private func speed(in document: XMLDocument) -> Double {
        guard let (x, y) = panTilt(in: document, element: "Speed") else { return 1 }
        let value = max(abs(x), abs(y))
        return value == 0 ? 1 : min(1, value)
    }

    private func clamp(_ value: Double, _ lower: Double, _ upper: Double) -> Double {
        min(upper, max(lower, value))
    }

    private func number(_ value: Double) -> String {
        String(format: "%.4f", locale: Locale(identifier: "en_US_POSIX"), value)
    }
}

// MARK: - WS-Discovery

/// Responde aos Probes de WS-Discovery para o controlador achar o Mac sem
/// digitar o endereço. Só anuncia o device service; nenhum comando sai.
nonisolated final class ONVIFDiscoveryResponder: @unchecked Sendable {
    private let queue: DispatchQueue
    private let multicast = "239.255.255.250"
    private let port: UInt16 = 3702
    private let endpoint: @Sendable () -> String
    private var fd: Int32 = -1
    private var source: DispatchSourceRead?

    init(queue: DispatchQueue, endpoint: @escaping @Sendable () -> String) {
        self.queue = queue
        self.endpoint = endpoint
    }

    func start() {
        queue.async { [weak self] in
            guard let self, self.fd < 0 else { return }
            let fd = socket(AF_INET, SOCK_DGRAM, 0)
            guard fd >= 0 else { return }

            var yes: Int32 = 1
            setsockopt(fd, SOL_SOCKET, SO_REUSEADDR, &yes, socklen_t(MemoryLayout<Int32>.size))
            setsockopt(fd, SOL_SOCKET, SO_REUSEPORT, &yes, socklen_t(MemoryLayout<Int32>.size))

            var address = sockaddr_in()
            address.sin_len = UInt8(MemoryLayout<sockaddr_in>.size)
            address.sin_family = sa_family_t(AF_INET)
            address.sin_port = self.port.bigEndian
            address.sin_addr.s_addr = 0
            let bound = withUnsafePointer(to: &address) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size))
                }
            }
            guard bound == 0 else {
                close(fd)
                return
            }

            var membership = ip_mreq()
            membership.imr_multiaddr.s_addr = inet_addr(self.multicast)
            membership.imr_interface.s_addr = 0
            setsockopt(fd, IPPROTO_IP, IP_ADD_MEMBERSHIP, &membership, socklen_t(MemoryLayout<ip_mreq>.size))

            let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: self.queue)
            source.setEventHandler { [weak self] in
                self?.receive(on: fd)
            }
            source.setCancelHandler {
                close(fd)
            }
            source.resume()

            self.fd = fd
            self.source = source
        }
    }

    func stop() {
        queue.async { [weak self] in
            guard let self else { return }
            self.source?.cancel()
            self.source = nil
            self.fd = -1
        }
    }

    private func receive(on fd: Int32) {
        var buffer = [UInt8](repeating: 0, count: 65_535)
        var from = sockaddr_storage()
        var fromLength = socklen_t(MemoryLayout<sockaddr_storage>.size)

        let count = buffer.withUnsafeMutableBytes { bytes in
            withUnsafeMutablePointer(to: &from) { pointer in
                pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                    recvfrom(fd, bytes.baseAddress, bytes.count, 0, $0, &fromLength)
                }
            }
        }
        guard count > 0 else { return }

        let request = String(decoding: buffer.prefix(count), as: UTF8.self)
        guard request.contains("Probe"), !request.contains("ProbeMatches") else { return }

        let response = probeMatch()
        let data = Array(response.utf8)
        _ = withUnsafePointer(to: &from) { pointer in
            pointer.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                sendto(fd, data, data.count, 0, $0, fromLength)
            }
        }
    }

    private func probeMatch() -> String {
        """
        <?xml version="1.0" encoding="UTF-8"?>
        <e:Envelope xmlns:e="http://www.w3.org/2003/05/soap-envelope" \
        xmlns:w="http://schemas.xmlsoap.org/ws/2004/08/addressing" \
        xmlns:d="http://schemas.xmlsoap.org/ws/2005/04/discovery" \
        xmlns:dn="http://www.onvif.org/ver10/network/wsdl">
          <e:Header>
            <w:MessageID>uuid:\(UUID().uuidString)</w:MessageID>
            <w:To>http://schemas.xmlsoap.org/ws/2004/08/addressing/role/anonymous</w:To>
            <w:Action>http://schemas.xmlsoap.org/ws/2005/04/discovery/ProbeMatches</w:Action>
          </e:Header>
          <e:Body>
            <d:ProbeMatches>
              <d:ProbeMatch>
                <w:EndpointReference><w:Address>urn:uuid:stools-gimbal-ptz</w:Address></w:EndpointReference>
                <d:Types>dn:NetworkVideoTransmitter</d:Types>
                <d:Scopes>onvif://www.onvif.org/name/STools%20Gimbal onvif://www.onvif.org/hardware/STools</d:Scopes>
                <d:XAddrs>\(endpoint())/onvif/device_service</d:XAddrs>
                <d:MetadataVersion>1</d:MetadataVersion>
              </d:ProbeMatch>
            </d:ProbeMatches>
          </e:Body>
        </e:Envelope>
        """
    }
}

// MARK: - HTTP

nonisolated private struct HTTPRequest {
    let method: String
    let path: String
    let headers: [String: String]
    let body: String

    static func parse(_ data: Data) -> HTTPRequest? {
        guard let separator = data.range(of: Data("\r\n\r\n".utf8)) else { return nil }
        guard let head = String(data: data[..<separator.lowerBound], encoding: .utf8) else { return nil }
        let lines = head.components(separatedBy: "\r\n")
        guard let requestLine = lines.first else { return nil }
        let parts = requestLine.split(separator: " ")
        guard parts.count >= 2 else { return nil }

        var headers: [String: String] = [:]
        for line in lines.dropFirst() {
            guard let colon = line.firstIndex(of: ":") else { continue }
            let name = line[..<colon].trimmingCharacters(in: .whitespaces).lowercased()
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            headers[name] = value
        }

        let length = Int(headers["content-length"] ?? "0") ?? 0
        let bodyStart = separator.upperBound
        guard data.count - bodyStart >= length else { return nil }
        let body = String(decoding: data[bodyStart..<(bodyStart + length)], as: UTF8.self)

        return HTTPRequest(
            method: String(parts[0]),
            path: String(parts[1]),
            headers: headers,
            body: body
        )
    }
}

// MARK: - IP local

/// Primeiro IPv4 de rede, preferindo a Wi-Fi/Ethernet (en0).
nonisolated func localIPv4() -> String? {
    var addresses: UnsafeMutablePointer<ifaddrs>?
    guard getifaddrs(&addresses) == 0, let first = addresses else { return nil }
    defer { freeifaddrs(addresses) }

    var fallback: String?
    var pointer: UnsafeMutablePointer<ifaddrs>? = first
    while let current = pointer {
        defer { pointer = current.pointee.ifa_next }
        guard let address = current.pointee.ifa_addr,
              address.pointee.sa_family == UInt8(AF_INET) else { continue }
        let name = String(cString: current.pointee.ifa_name)
        guard name != "lo0" else { continue }

        var host = [CChar](repeating: 0, count: Int(NI_MAXHOST))
        guard getnameinfo(
            address,
            socklen_t(address.pointee.sa_len),
            &host,
            socklen_t(host.count),
            nil,
            0,
            NI_NUMERICHOST
        ) == 0 else { continue }

        let ip = String(cString: host)
        guard !ip.hasPrefix("169.254") else { continue }
        if name == "en0" { return ip }
        if fallback == nil { fallback = ip }
    }
    return fallback
}

#endif
