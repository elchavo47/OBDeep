import Foundation

enum VINLookup {
    struct Result: Decodable {
        let make: String?
        let model: String?
        let year: String?
        let fuel: String?
        let transmission: String?
        let errorCode: String?

        enum CodingKeys: String, CodingKey {
            case make = "Make", model = "Model", year = "ModelYear", fuel = "FuelTypePrimary"
            case transmission = "TransmissionStyle", errorCode = "ErrorCode"
        }
    }

    private struct Payload: Decodable {
        let Results: [Result]
    }

    static func details(_ vin: String) async throws -> Result {
        guard ELM.isVIN(vin),
              let url = URL(string: "https://vpic.nhtsa.dot.gov/api/vehicles/DecodeVinValues/\(vin)?format=json") else { throw OBDError.invalid }
        let config = URLSessionConfiguration.ephemeral
        config.urlCache = nil
        let session = URLSession(configuration: config)
        defer { session.finishTasksAndInvalidate() }
        let (data, response) = try await session.data(for: URLRequest(url: url, timeoutInterval: 8))
        guard let http = response as? HTTPURLResponse, http.statusCode == 200,
              http.url?.host == url.host, http.url?.scheme == "https", data.count <= 262_144,
              let result = try JSONDecoder().decode(Payload.self, from: data).Results.first,
              result.errorCode == "0", let make = result.make, !make.isEmpty,
              let model = result.model, !model.isEmpty else { throw OBDError.noData }
        return result
    }
}
