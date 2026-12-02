require "csv"

# Sets each loan's disbursement date to its SHG's linkage date, for loans saved
# before the two were kept in step. Only the disbursement date changes: EMI
# dates already come from the linkage date, and amounts and payments are kept.
class DisbursementLinkageSync
  Change = Struct.new(:loan, :old_date, :new_date, keyword_init: true)

  def initialize(shg_ids: nil)
    @shg_ids = Array(shg_ids).compact_blank
  end

  def changes
    loans.map { |loan| Change.new(loan: loan, old_date: loan.distribution_date, new_date: loan.shg.linkage_date) }
  end

  def apply!
    change_rows = changes
    timestamp = Time.current
    ShgLoan.transaction do
      change_rows.each { |change| change.loan.update_columns(distribution_date: change.new_date, updated_at: timestamp) }
    end
    change_rows
  end

  def to_csv(change_rows = changes)
    CSV.generate do |csv|
      csv << [ "Loan ID", "Loan No", "Member", "SHG ID", "SHG", "Old Disbursement Date", "New Disbursement Date (Linkage Date)" ]
      change_rows.each do |change|
        loan = change.loan
        csv << [ loan.id, loan.shg_member&.loan_no, loan.shg_member&.name, loan.shg_id, loan.shg.name, change.old_date, change.new_date ]
      end
    end
  end

  private

  def loans
    relation = ShgLoan.joins(:shg)
      .where.not(shgs: { linkage_date: nil })
      .where("shg_loans.distribution_date IS DISTINCT FROM shgs.linkage_date")
      .includes(:shg, :shg_member)
      .order(:shg_id, :id)
    relation = relation.where(shg_id: @shg_ids) if @shg_ids.any?
    relation.to_a
  end
end
