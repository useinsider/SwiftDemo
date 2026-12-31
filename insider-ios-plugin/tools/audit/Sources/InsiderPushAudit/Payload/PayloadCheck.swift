import Foundation

/// Checks an APNs payload of an Insider push for the fields the rich push path needs.
/// Field names follow the InsiderMobileAdvancedNotification SDK: the main image is
/// `image_url`, Insider pushes carry `source: "Insider"`, carousel pushes carry
/// `insider_int_push` and per-slide `image_url`s.
enum PayloadCheck {
    static func run(data: Data, label: String) -> AuditReport {
        var report = AuditReport(projectPath: label)
        var s = AuditSection(title: "APNs payload")

        guard let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            s.add("Payload format", .fail("Not a JSON object.", fix: "Paste the payload as JSON, e.g. {\"aps\": {...}, \"source\": \"Insider\", \"image_url\": \"https://...\"}."))
            report.sections = [s]
            return report
        }
        let payload = json["aps"] != nil ? json : (json.values.compactMap { $0 as? [String: Any] }.first { $0["aps"] != nil } ?? json)

        guard let aps = payload["aps"] as? [String: Any] else {
            s.add("aps", .fail("The payload has no \"aps\" dictionary, so it is not an APNs payload.",
                fix: "Copy the full payload as delivered to the device (it starts with \"aps\")."))
            report.sections = [s]
            return report
        }

        let mutable = (aps["mutable-content"] as? Int) ?? Int("\(aps["mutable-content"] ?? "")")
        s.add("aps.mutable-content", mutable == 1
            ? .pass("1: iOS runs the Notification Service Extension")
            : .fail("mutable-content is \(aps["mutable-content"].map { "\($0)" } ?? "missing"), so iOS never runs the Notification Service Extension and no image can be attached.",
                fix: "Check that the campaign has an image (for a dynamic image, that its fallback image is set). If it does, share this payload with Insider support."))

        s.add("aps.alert", aps["alert"] != nil
            ? .pass("Present")
            : .warn("No alert: the notification has no visible text.", fix: "Check the campaign title and message."))

        let source = payload["source"] as? String
        s.add("source", source == "Insider"
            ? .pass("\"Insider\"")
            : .fail("source is \(source.map { "\"\($0)\"" } ?? "missing"); the SDK only downloads images for pushes with source \"Insider\".",
                fix: "Make sure the push is sent from Insider; a push from another provider will not be handled by showInsiderRichPush."))

        let interactive = payload["insider_int_push"] != nil
        if interactive {
            let category = aps["category"] as? String
            s.add("aps.category", category == "insider_int_push"
                ? .pass("\"insider_int_push\": the carousel content extension is used")
                : .fail("Carousel push but aps.category is \(category.map { "\"\($0)\"" } ?? "missing"), so the content extension is not shown.",
                    fix: "Carousel pushes must carry aps.category = \"insider_int_push\". Share this payload with Insider support."))
            let slides = slideImageURLs(payload)
            if slides.isEmpty {
                s.add("Carousel slides", .warn("No slide image_url found.", fix: "Check the carousel slides in the campaign."))
            } else {
                for (i, url) in slides.enumerated() { s.add("Slide \(i + 1) image_url", imageURLStatus(url)) }
            }
        }

        if let image = payload["image_url"] as? String, !image.isEmpty {
            s.add("image_url", imageURLStatus(image))
        } else if !interactive {
            s.add("image_url", .fail("No image_url in the payload, so there is no image to download.",
                fix: "Check that the campaign has an image. For a dynamic image, make sure its fallback image is set."))
        }

        let missingCampaign = ["camp_id", "camp_type", "variant_id"].filter { payload[$0] == nil }
        s.add("Campaign info", missingCampaign.isEmpty
            ? .pass("camp_id, camp_type and variant_id present")
            : .warn("Missing: \(missingCampaign.joined(separator: ", ")). The SDK logs \"Push campaign info (missing)\" and reporting may be affected.",
                fix: "Copy the payload of a push sent from an Insider campaign, not a hand-made test push."))

        report.sections = [s]
        return report
    }

    private static func imageURLStatus(_ raw: String) -> CheckStatus {
        guard let url = URL(string: raw), let scheme = url.scheme?.lowercased() else {
            return .fail("\"\(raw)\" is not a valid URL.", fix: "Check the image URL in the campaign.")
        }
        if scheme == "http" {
            return .warn("\(raw) uses HTTP. iOS blocks HTTP downloads in the service extension unless App Transport Security allows them.",
                fix: "Use an HTTPS image URL.")
        }
        let ext = url.pathExtension.lowercased()
        if ["jpg", "jpeg", "png", "gif"].contains(ext) { return .pass(raw) }
        return .info("\(raw): the file type is taken from the server's MIME type (supported: JPEG, PNG, GIF; video is not supported). Images must download within 15 seconds.")
    }

    private static func slideImageURLs(_ payload: [String: Any]) -> [String] {
        var candidates: [Any] = [payload["slides"] as Any]
        if let intPush = payload["insider_int_push"] {
            if let dict = intPush as? [String: Any] { candidates.append(dict["slides"] as Any) }
            if let text = intPush as? String, let data = text.data(using: .utf8),
               let obj = try? JSONSerialization.jsonObject(with: data) {
                candidates.append(obj)
                if let dict = obj as? [String: Any] { candidates.append(dict["slides"] as Any) }
            }
        }
        if let text = payload["slides"] as? String, let data = text.data(using: .utf8),
           let obj = try? JSONSerialization.jsonObject(with: data) { candidates.append(obj) }
        for candidate in candidates {
            if let slides = candidate as? [[String: Any]] {
                let urls = slides.compactMap { $0["image_url"] as? String }
                if !urls.isEmpty { return urls }
            }
        }
        return []
    }
}
