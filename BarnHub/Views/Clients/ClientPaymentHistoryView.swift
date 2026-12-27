import SwiftUI
import SwiftData

struct ClientPaymentHistoryView: View {
    let clientID: PersistentIdentifier
    @Environment(\.modelContext) private var modelContext
    @Environment(Router.self) private var router

    private var client: Client? {
        modelContext.existingModel(for: clientID)
    }

    @Query private var sortedTransactions: [Transaction]

    init(clientID: PersistentIdentifier) {
        self.clientID = clientID
        _sortedTransactions = Query(filter: Transaction.forClient(clientID), sort: \Transaction.date, order: .reverse)
    }

    var body: some View {
        let sorted = sortedTransactions
        let balance = ClientBalance(sorted)

        return Group {
            if let client {
                if sorted.isEmpty {
                    EmptyStateView(
                        icon: "dollarsign.circle",
                        title: "No Transactions",
                        subtitle: "No payment history for \(client.fullName)."
                    )
                } else {
                    List {
                        Section {
                            LabeledContent("Total", value: balance.charged.asCurrency)
                            LabeledContent("Paid") {
                                Text(balance.paid.asCurrency)
                                    .foregroundStyle(.green)
                            }
                            LabeledContent("Unpaid") {
                                Text(balance.unpaid.asCurrency)
                                    .foregroundStyle(balance.unpaid > 0 ? .red : .secondary)
                            }
                            if balance.linkedExpenses > 0 {
                                LabeledContent("Linked Expenses", value: (-balance.linkedExpenses).asCurrency)
                            }
                        } header: {
                            Text("Summary")
                        } footer: {
                            if balance.linkedExpenses > 0 {
                                Text("Total, Paid and Unpaid count charges to the client only. Expenses linked to the client are the barn's own costs, so they aren't part of what the client owes.")
                            }
                        }

                        Section {
                            ForEach(sorted, id: \.persistentModelID) { transaction in
                                Button {
                                    router.navigate(to: AccountingRoute.edit(transaction.persistentModelID))
                                } label: {
                                    HStack {
                                        VStack(alignment: .leading, spacing: 4) {
                                            Text(transaction.category.displayName)
                                                .font(.subheadline)
                                                .fontWeight(.medium)
                                            Text(transaction.date.shortFormatted)
                                                .font(.caption)
                                                .foregroundStyle(.secondary)
                                            if !transaction.memo.isEmpty {
                                                Text(transaction.memo)
                                                    .font(.caption)
                                                    .foregroundStyle(.secondary)
                                                    .lineLimit(2)
                                            }
                                        }

                                        Spacer()

                                        VStack(alignment: .trailing, spacing: 4) {
                                            Text(transaction.signedAmount.asCurrency)
                                                .font(.subheadline)
                                                .fontWeight(.medium)
                                                .foregroundStyle(transaction.type == .income ? .green : .primary)
                                            Label(
                                                transaction.isPaid ? "Paid" : "Unpaid",
                                                systemImage: transaction.isPaid ? "checkmark.circle.fill" : "xmark.circle.fill"
                                            )
                                            .font(.caption2)
                                            .foregroundStyle(transaction.isPaid ? .green : .red)
                                        }
                                    }
                                }
                                // Not .buttonStyle(.plain): in a Mac list a plain
                                // button's click only selects the row.
                                .foregroundStyle(.primary)
                            }
                        }
                    }
                }
            } else {
                EmptyStateView(
                    icon: "exclamationmark.triangle",
                    title: "Client Not Found",
                    subtitle: "This client may have been deleted."
                )
            }
        }
        .navigationTitle("Payment History")
        .inlineNavTitle()
    }
}
