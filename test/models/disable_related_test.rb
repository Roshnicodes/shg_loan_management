require "test_helper"

class DisableRelatedTest < ActiveSupport::TestCase
  setup do
    @shg = shgs(:one)
    @shg.update_columns(active: true, approval_status: "pending_dc", linkage_date: Date.new(2026, 9, 10))
    @member = member_named("Cascade Member", "123456789089", "9876543289")
    @other_member = member_named("Cascade Other", "123456789090", "9876543290")
    @loan = loan_for(@member)
    @other_loan = loan_for(@other_member)
    @visit = VisitRecord.new(shg: @shg, village: @shg.village, shg_member: @member, created_by: users(:one), visit_date: Date.current, purpose: "Check")
    @visit.save!(validate: false)
  end

  test "disabling an SHG disables its members, loans and visits" do
    Shg.disable_with_related!([ @shg.id ])

    assert_not @shg.reload.active
    assert_not @member.reload.active
    assert_not @other_member.reload.active
    assert_not @loan.reload.active
    assert_not @other_loan.reload.active
    assert_not @visit.reload.active
  end

  test "disabling a member disables only that member's loans and visits" do
    ShgMember.disable_with_related!([ @member.id ])

    assert_not @member.reload.active
    assert_not @loan.reload.active
    assert_not @visit.reload.active
    assert @shg.reload.active
    assert @other_member.reload.active
    assert @other_loan.reload.active
  end

  private

  def member_named(name, aadhaar, mobile)
    ShgMember.create!(
      shg: @shg, occupation: occupations(:one), activity: activities(:one), name: name,
      spouse_father_name: "Guardian", gender: "Female", dob: Date.new(1990, 1, 1),
      mobile: mobile, monthly_income: 10_000, aadhaar_no: aadhaar
    )
  end

  def loan_for(member)
    ShgLoan.create!(
      shg: @shg, shg_member: member, product: products(:one), activity: activities(:one),
      loan_status: loan_statuses(:one), created_by: users(:one), distribution_date: Date.new(2026, 9, 10),
      geography_type: "Rural", loan_term_type: "Monthly", loan_term: 3, principal_amount: 3_000, interest_percent: 1.0
    )
  end
end
