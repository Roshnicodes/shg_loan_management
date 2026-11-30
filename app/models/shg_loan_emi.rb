class ShgLoanEmi < ApplicationRecord
  belongs_to :shg_loan

  STATUSES = [ "pending", "paid", "overdue" ].freeze

  validates :installment_no, :due_date, presence: true
  validates :due_amount, numericality: { greater_than_or_equal_to: 0 }
  validates :paid_amount, numericality: { greater_than_or_equal_to: 0 }
  validates :status, inclusion: { in: STATUSES }

  before_save :sync_status
  after_commit :sync_loan_status, on: %i[create update]

  def remaining_amount
    due_amount.to_d - paid_amount.to_d
  end

  # Programme rule: once an installment's date arrives it counts as collected.
  # Only what is shown changes; paid_amount stays as recorded.
  def self.collected_for(due_date, due_amount, paid_amount, as_of = Date.current)
    return paid_amount.to_d unless due_date && due_date <= as_of

    [ paid_amount.to_d, due_amount.to_d ].max
  end

  # The same rule for SQL sums over shg_loan_emis.
  def self.collected_sql(as_of = Date.current)
    sanitize_sql_array([
      "CASE WHEN shg_loan_emis.due_date <= ? THEN GREATEST(shg_loan_emis.paid_amount, shg_loan_emis.due_amount) ELSE shg_loan_emis.paid_amount END",
      as_of
    ])
  end

  def collected_amount
    self.class.collected_for(due_date, due_amount, paid_amount)
  end

  def pending_amount
    [ due_amount.to_d - collected_amount, 0.to_d ].max
  end

  def overdue?
    remaining_amount.positive? && due_date < Date.current
  end

  def mark_paid!(amount = nil)
    payment = amount.presence ? amount.to_d : remaining_amount
    update!(paid_amount: [ paid_amount.to_d + payment, due_amount.to_d ].min, paid_on: Date.current)
  end

  private

  def sync_status
    self.status =
      if remaining_amount <= 0
        "paid"
      elsif due_date < Date.current
        "overdue"
      else
        "pending"
      end
  end

  def sync_loan_status
    loan = shg_loan
    return if loan.destroyed?

    status =
      if loan.closed?
        LoanStatus.find_by(code: "CLOSED")
      elsif loan.shg_loan_emis.any?(&:overdue?)
        LoanStatus.find_by(code: "OVERDUE")
      else
        LoanStatus.default_active
      end

    loan.update_column(:loan_status_id, status.id) if status && loan.loan_status_id != status.id
  end
end
