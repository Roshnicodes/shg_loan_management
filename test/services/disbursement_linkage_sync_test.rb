require "test_helper"

class DisbursementLinkageSyncTest < ActiveSupport::TestCase
  setup do
    @shg = shgs(:one)
    @shg.update_columns(linkage_date: Date.new(2026, 9, 10), active: true, approval_status: "pending_dc")
    member = ShgMember.create!(
      shg: @shg, occupation: occupations(:one), activity: activities(:one), name: "Sync Member",
      spouse_father_name: "Sync Guardian", gender: "Female", dob: Date.new(1990, 1, 1),
      mobile: "9876543288", monthly_income: 10_000, aadhaar_no: "123456789088"
    )
    @loan = ShgLoan.create!(
      shg: @shg, shg_member: member, product: products(:one), activity: activities(:one),
      loan_status: loan_statuses(:one), created_by: users(:one), distribution_date: Date.new(2026, 9, 10),
      geography_type: "Rural", loan_term_type: "Monthly", loan_term: 3, principal_amount: 3_000, interest_percent: 1.0
    )
    # An older loan saved before disbursement followed the linkage date.
    @loan.update_columns(distribution_date: Date.new(2026, 9, 14))
  end

  test "preview lists the loan without changing it" do
    change = DisbursementLinkageSync.new.changes.find { |row| row.loan.id == @loan.id }

    assert_equal Date.new(2026, 9, 10), change.new_date
    assert_equal Date.new(2026, 9, 14), @loan.reload.distribution_date
  end

  test "apply sets the linkage date and keeps EMIs and payments" do
    @loan.shg_loan_emis.order(:installment_no).first.update_columns(paid_amount: 500)
    emis_before = @loan.shg_loan_emis.order(:installment_no).pluck(:id, :due_date, :due_amount, :paid_amount)

    DisbursementLinkageSync.new(shg_ids: [ @shg.id ]).apply!

    assert_equal Date.new(2026, 9, 10), @loan.reload.distribution_date
    assert_equal emis_before, @loan.shg_loan_emis.order(:installment_no).pluck(:id, :due_date, :due_amount, :paid_amount)
    assert_empty DisbursementLinkageSync.new(shg_ids: [ @shg.id ]).changes
  end
end
