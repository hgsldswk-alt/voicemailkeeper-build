import StoreKit
import SwiftUI

@MainActor
final class Purchases: ObservableObject {
    @Published private(set) var hasPro = false
    @Published private(set) var product: Product?
    @Published private(set) var busy = false
    @Published private(set) var notice: String?
    private var vault: Vault?
    private var updates: Task<Void, Never>?
    private var refreshJob: Task<Void, Error>?

    func start(_ vault: Vault) async throws {
        self.vault = vault
        if Launch.testing {
            hasPro = try await offMain { try vault.hasPro() }
            return
        }
        updates?.cancel()
        updates = Task { [weak self] in
            for await result in StoreKit.Transaction.updates {
                guard let self, case .verified(let transaction) = result,
                      transaction.productID == Launch.proProductID else { continue }
                do {
                    try await self.refresh()
                    await transaction.finish()
                } catch {
                    self.notice = L.t("pro.failure")
                }
            }
        }
        hasPro = try await offMain { try vault.hasPro() }
        try await refresh()
    }

    deinit { updates?.cancel() }

    func refresh() async throws {
        guard let vault, !Launch.testing else { return }
        let previous = refreshJob
        let job = Task { [weak self] in
            _ = try? await previous?.value
            guard let self else { return }
            try await self.updateEntitlement(in: vault)
        }
        refreshJob = job
        try await job.value
    }

    private func updateEntitlement(in vault: Vault) async throws {
        var entitled = false
        for await result in StoreKit.Transaction.currentEntitlements {
            if case .verified(let transaction) = result, transaction.productID == Launch.proProductID,
               transaction.productType == .nonConsumable, transaction.revocationDate == nil {
                entitled = true
            }
        }
        let value = entitled
        try await offMain { try vault.setPro(value) }
        hasPro = value
    }

    func loadProduct() async {
        guard !Launch.testing, product == nil, !busy else { return }
        busy = true
        defer { busy = false }
        do {
            product = try await Product.products(for: [Launch.proProductID]).first { $0.type == .nonConsumable }
            notice = product == nil ? L.t("pro.unavailable") : nil
        } catch {
            notice = L.t("pro.unavailable")
        }
    }

    func purchase() async {
        guard let product, !busy else { return }
        busy = true
        notice = nil
        defer { busy = false }
        do {
            switch try await product.purchase() {
            case .success(let result):
                guard case .verified(let transaction) = result, transaction.productID == Launch.proProductID
                else { throw KeeperError.storage }
                try await refresh()
                await transaction.finish()
            case .pending: notice = L.t("pro.pending")
            case .userCancelled: break
            @unknown default: notice = L.t("pro.failure")
            }
        } catch {
            notice = L.t("pro.failure")
        }
    }

    func restore() async {
        guard !Launch.testing, !busy else { return }
        busy = true
        notice = nil
        defer { busy = false }
        do {
            try await AppStore.sync()
            try await refresh()
            if !hasPro { notice = L.t("pro.noPurchase") }
        } catch {
            notice = L.t("pro.failure")
        }
    }
}

struct PaywallView: View {
    @ObservedObject var purchases: Purchases
    let close: () -> Void

    var body: some View {
        KeeperPage {
            HStack {
                Spacer()
                IconControl(symbol: "xmark", label: L.t("close"), id: "pro.close", action: close)
            }
            VStack(alignment: .leading, spacing: 14) {
                Image(systemName: "heart.text.square.fill")
                    .font(.largeTitle).foregroundStyle(Theme.accent).accessibilityHidden(true)
                PageTitle(title: L.t("pro.title"), subtitle: L.t("pro.subtitle"))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(20)
            .background(LinearGradient(colors: [Theme.tint, Theme.card], startPoint: .topLeading, endPoint: .bottomTrailing),
                        in: RoundedRectangle(cornerRadius: 18))

            VStack(alignment: .leading, spacing: 14) {
                Label(L.t("pro.free"), systemImage: "person")
                    .accessibilityIdentifier("pro.free")
                Label(L.t("pro.unlimited"), systemImage: "photo.on.rectangle.angled")
                Label(L.t("pro.backup"), systemImage: "archivebox")
            }
            .foregroundStyle(Theme.ink)
            .frame(maxWidth: .infinity, alignment: .leading).padding(16).modifier(Theme.panel())

            if let notice = purchases.notice {
                Text(notice).font(.footnote).accessibilityIdentifier("pro.notice")
            }
            if purchases.busy { Busy() }
            if let price = displayPrice {
                KeeperButton(title: L.f("pro.buy", price), symbol: "lock.open", primary: true, id: "pro.buy") {
                    Task { await purchases.purchase() }
                }
                .disabled(purchases.busy)
            } else if !Launch.testing && !purchases.busy {
                KeeperButton(title: L.t("retry"), primary: true, id: "pro.retry") {
                    Task { await purchases.loadProduct() }
                }
            }
            KeeperButton(title: L.t("pro.restore"), id: "pro.restore") {
                Task { await purchases.restore() }
            }
            .disabled(purchases.busy)
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("pro.paywall")
        .task { await purchases.loadProduct() }
        .onChange(of: purchases.hasPro) { _, active in if active { close() } }
    }

    private var displayPrice: String? {
        #if DEBUG
        if Launch.testing && Launch.arguments.contains("-iap-review-shot") { return "US$3.99" }
        #endif
        return purchases.product?.displayPrice
    }
}
