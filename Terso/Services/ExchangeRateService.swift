import Foundation

/// Fetches public no-key exchange rates and caches them locally per day for offline use.
nonisolated struct ExchangeRateService: Sendable {
    private let session: URLSession

    init(session: URLSession = .shared) {
        self.session = session
    }

    func fetchLatestRates() async -> ExchangeRateSnapshot? {
        if let snapshot = await fetchFromOpenERAPI() {
            return snapshot
        }
        return await fetchFromFrankfurter()
    }

    private func fetchFromOpenERAPI() async -> ExchangeRateSnapshot? {
        guard let url = URL(string: "https://open.er-api.com/v6/latest/USD") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let ratesAny = json["rates"] as? [String: Any]
            else { return nil }

            var rates: [String: Double] = ["USD": 1.0]
            for (k, v) in ratesAny {
                if let num = v as? NSNumber {
                    rates[k.uppercased()] = num.doubleValue
                }
            }
            guard rates.count > 10 else { return nil }

            let now = Date()
            let dayFormatter = DateFormatter()
            dayFormatter.dateFormat = "yyyy-MM-dd"
            return ExchangeRateSnapshot(
                baseCurrency: "USD",
                rates: rates,
                sourceName: "ExchangeRate-API",
                updatedAt: now,
                dateString: dayFormatter.string(from: now)
            )
        } catch {
            return nil
        }
    }

    private func fetchFromFrankfurter() async -> ExchangeRateSnapshot? {
        guard let url = URL(string: "https://api.frankfurter.dev/v1/latest?base=USD") else { return nil }
        var request = URLRequest(url: url)
        request.timeoutInterval = 12
        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse, (200 ..< 300).contains(http.statusCode),
                  let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                  let ratesAny = json["rates"] as? [String: Any]
            else { return nil }

            var rates: [String: Double] = ["USD": 1.0]
            for (k, v) in ratesAny {
                if let num = v as? NSNumber {
                    rates[k.uppercased()] = num.doubleValue
                }
            }
            guard rates.count > 10 else { return nil }

            let dateString = (json["date"] as? String) ?? {
                let df = DateFormatter()
                df.dateFormat = "yyyy-MM-dd"
                return df.string(from: Date())
            }()

            return ExchangeRateSnapshot(
                baseCurrency: "USD",
                rates: rates,
                sourceName: "Frankfurter",
                updatedAt: Date(),
                dateString: dateString
            )
        } catch {
            return nil
        }
    }
}
