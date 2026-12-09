// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {CinderTierPaymaster} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
    function expectRevert(bytes calldata reason) external;
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function addr(uint256 privateKey) external returns (address);
}

contract MockERC20 {
    mapping(address => uint256) public balanceOf;
    bool private failTransfers;

    function setFailTransfers(bool value) external {
        failTransfers = value;
    }

    function mint(address to, uint256 amount) external {
        balanceOf[to] += amount;
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract CinderTierPaymasterFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    uint256 private constant SPONSOR_KEY = 0xA11CE;
    uint64 private constant DEADLINE = type(uint64).max;
    address private constant OPERATOR = address(0xBEEF);
    address private constant GUARDIAN = address(0xCAFE);
    address private constant ENTRY_POINT = address(0xE11A);
    address private constant ACCOUNT = address(0xACCA);
    address private constant BOB = address(0xB0B);

    struct Fixture {
        MockERC20 token;
        CinderTierPaymaster paymaster;
        address sponsor;
    }

    struct Auth {
        uint8 v;
        bytes32 r;
        bytes32 s;
    }

    event Deposited(address indexed sponsor, uint256 requested, uint256 credited);
    event Withdrawn(address indexed sponsor, uint256 amount);
    event SponsorshipValidated(
        bytes32 indexed operationId,
        address indexed sponsor,
        address indexed account,
        uint256 reservedAmount,
        uint256 maxGasCost,
        uint64 feeBps
    );
    event SponsorshipCancelled(bytes32 indexed operationId, address indexed sponsor, uint256 amount);
    event SponsorshipSettled(
        bytes32 indexed operationId,
        address indexed sponsor,
        address indexed account,
        uint256 actualGasCost,
        uint256 fee,
        uint256 charge,
        uint256 refunded
    );
    event PauseUpdated(address indexed guardian, bool paused);

    function _fixture() private returns (Fixture memory) {
        MockERC20 token = new MockERC20();
        CinderTierPaymaster paymaster = new CinderTierPaymaster(
            address(token), OPERATOR, GUARDIAN, ENTRY_POINT
        );
        return Fixture(token, paymaster, vm.addr(SPONSOR_KEY));
    }

    function _deposit(Fixture memory f, uint256 amount) private {
        f.token.mint(f.sponsor, amount);
        vm.prank(f.sponsor);
        f.paymaster.deposit(amount);
    }

    function _auth(bytes32 digest) private returns (Auth memory) {
        (uint8 v, bytes32 r, bytes32 s) = vm.sign(SPONSOR_KEY, digest);
        return Auth(v, r, s);
    }

    function _validate(
        Fixture memory f,
        address account,
        uint256 maxGasCost
    ) private returns (bytes32) {
        uint256 nonce = f.paymaster.nonceOf(f.sponsor);
        bytes32 digest = f.paymaster.sponsorshipDigest(
            f.sponsor, account, maxGasCost, nonce, DEADLINE
        );
        Auth memory a = _auth(digest);
        vm.prank(ENTRY_POINT);
        f.paymaster.validateSponsorship(
            f.sponsor, account, maxGasCost, nonce, DEADLINE, a.v, a.r, a.s
        );
        return digest;
    }

    function _checkReservation(
        CinderTierPaymaster paymaster,
        bytes32 operationId,
        address expectedSponsor,
        address expectedAccount,
        uint256 expectedAmount
    ) private view {
        (
            address sponsor,
            address account,
            uint256 amount,
            uint256 maxGasCost,
            uint64 feeBps,
            bool active
        ) = paymaster.reservationOf(operationId);
        require(sponsor == expectedSponsor && account == expectedAccount);
        require(amount == expectedAmount && maxGasCost == 1000);
        require(feeBps == 1000 && active);
    }

    function testDepositWithdrawAndConstructorViews() external {
        Fixture memory f = _fixture();
        f.token.mint(f.sponsor, 1000);

        require(f.paymaster.depositToken() == address(f.token));
        require(f.paymaster.operator() == OPERATOR);
        require(f.paymaster.guardian() == GUARDIAN);
        require(f.paymaster.entryPoint() == ENTRY_POINT);
        require(f.paymaster.tokenAllowed(address(f.token)));
        require(!f.paymaster.tokenAllowed(address(0x1234)));
        require(!f.paymaster.isPaused());

        vm.expectEmit(true, false, false, true, address(f.paymaster));
        emit Deposited(f.sponsor, 400, 400);
        vm.prank(f.sponsor);
        f.paymaster.deposit(400);

        require(f.paymaster.depositsOf(f.sponsor) == 400);
        require(f.token.balanceOf(address(f.paymaster)) == 400);
        require(f.token.balanceOf(f.sponsor) == 600);

        vm.expectEmit(true, false, false, true, address(f.paymaster));
        emit Withdrawn(f.sponsor, 150);
        vm.prank(f.sponsor);
        f.paymaster.withdraw(150);

        require(f.paymaster.depositsOf(f.sponsor) == 250);
        require(f.token.balanceOf(address(f.paymaster)) == 250);
        require(f.token.balanceOf(f.sponsor) == 750);
    }

    function testValidationReservesAndCancellationReleases() external {
        Fixture memory f = _fixture();
        _deposit(f, 2000);
        bytes32 id = f.paymaster.sponsorshipDigest(f.sponsor, ACCOUNT, 1000, 0, DEADLINE);

        vm.expectEmit(true, true, true, true, address(f.paymaster));
        emit SponsorshipValidated(id, f.sponsor, ACCOUNT, 1100, 1000, 1000);
        require(_validate(f, ACCOUNT, 1000) == id);

        require(f.paymaster.depositsOf(f.sponsor) == 900);
        require(f.paymaster.reservedOf(f.sponsor) == 1100);
        require(f.paymaster.nonceOf(f.sponsor) == 1);
        _checkReservation(f.paymaster, id, f.sponsor, ACCOUNT, 1100);

        vm.expectRevert(abi.encodeWithSelector(IContract.ReservationActive.selector));
        vm.prank(ENTRY_POINT);
        f.paymaster.validateSponsorship(
            f.sponsor, ACCOUNT, 100, 1, DEADLINE, 27, bytes32(0), bytes32(0)
        );

        vm.expectEmit(true, true, false, true, address(f.paymaster));
        emit SponsorshipCancelled(id, f.sponsor, 1100);
        vm.prank(ACCOUNT);
        f.paymaster.cancelSponsorship(id);

        require(f.paymaster.depositsOf(f.sponsor) == 2000);
        require(f.paymaster.reservedOf(f.sponsor) == 0);
        require(f.paymaster.refundsOf(f.sponsor) == 1100);
        require(f.paymaster.chargesOf(ACCOUNT) == 0);
    }

    function testSettlementAdvancesVolumeTiers() external {
        Fixture memory f = _fixture();
        _deposit(f, 10000);
        bytes32 id = _validate(f, ACCOUNT, 4000);

        vm.expectEmit(true, true, true, true, address(f.paymaster));
        emit SponsorshipSettled(id, f.sponsor, ACCOUNT, 4000, 400, 4400, 0);
        vm.prank(ENTRY_POINT);
        f.paymaster.postOp(id, 4000);

        require(f.token.balanceOf(OPERATOR) == 4400);
        require(f.paymaster.chargesOf(ACCOUNT) == 4400);
        require(f.paymaster.volumeOf(ACCOUNT) == 4000);
        require(f.paymaster.feeBpsFor(ACCOUNT) == 500);
        require(f.paymaster.quoteFee(ACCOUNT, 1000) == 50);
        require(f.paymaster.depositsOf(f.sponsor) == 5600);
        require(f.paymaster.refundsOf(f.sponsor) == 0);

        id = _validate(f, ACCOUNT, 1000);
        require(f.paymaster.reservedOf(f.sponsor) == 1050);
        vm.prank(ENTRY_POINT);
        f.paymaster.postOp(id, 1000);

        require(f.token.balanceOf(OPERATOR) == 5450);
        require(f.paymaster.chargesOf(ACCOUNT) == 5450);
        require(f.paymaster.volumeOf(ACCOUNT) == 5000);
        require(f.paymaster.feeBpsFor(ACCOUNT) == 200);
        require(f.paymaster.quoteFee(ACCOUNT, 1000) == 20);
        require(f.paymaster.depositsOf(f.sponsor) == 4550);
        require(f.paymaster.reservedOf(f.sponsor) == 0);
    }

    function testSponsorsAndOperatorHaveIndependentBudgetPaths() external {
        Fixture memory f = _fixture();
        _deposit(f, 2000);
        f.token.mint(BOB, 500);
        vm.prank(BOB);
        f.paymaster.deposit(500);
        bytes32 id = _validate(f, ACCOUNT, 1000);

        require(f.paymaster.depositsOf(f.sponsor) == 900);
        require(f.paymaster.reservedOf(f.sponsor) == 1100);
        require(f.paymaster.depositsOf(BOB) == 500);
        require(f.paymaster.reservedOf(BOB) == 0);

        vm.expectRevert(abi.encodeWithSelector(IContract.NotEntryPoint.selector));
        vm.prank(OPERATOR);
        f.paymaster.postOp(id, 100);

        vm.prank(BOB);
        f.paymaster.withdraw(50);
        require(f.paymaster.depositsOf(BOB) == 450);
        require(f.paymaster.depositsOf(f.sponsor) == 900);

        vm.expectRevert(abi.encodeWithSelector(IContract.InsufficientDeposit.selector));
        vm.prank(f.sponsor);
        f.paymaster.withdraw(901);

        vm.prank(f.sponsor);
        f.paymaster.withdraw(900);
        require(f.paymaster.depositsOf(f.sponsor) == 0);
        require(f.paymaster.reservedOf(f.sponsor) == 1100);
        require(f.token.balanceOf(address(f.paymaster)) == 1550);
    }

    function testPauseAllowsSettlementAndWithdrawal() external {
        Fixture memory f = _fixture();
        _deposit(f, 2000);
        bytes32 id = _validate(f, ACCOUNT, 1000);

        vm.expectRevert(abi.encodeWithSelector(IContract.NotGuardian.selector));
        vm.prank(OPERATOR);
        f.paymaster.setPaused(true);

        vm.expectEmit(true, false, false, true, address(f.paymaster));
        emit PauseUpdated(GUARDIAN, true);
        vm.prank(GUARDIAN);
        f.paymaster.setPaused(true);
        require(f.paymaster.isPaused());

        vm.expectRevert(abi.encodeWithSelector(IContract.ContractPaused.selector));
        vm.prank(f.sponsor);
        f.paymaster.deposit(1);

        vm.expectRevert(abi.encodeWithSelector(IContract.ContractPaused.selector));
        vm.prank(ENTRY_POINT);
        f.paymaster.validateSponsorship(
            f.sponsor, ACCOUNT, 100, 1, DEADLINE, 27, bytes32(0), bytes32(0)
        );

        vm.prank(ENTRY_POINT);
        f.paymaster.postOp(id, 100);
        require(f.token.balanceOf(OPERATOR) == 110);
        require(f.paymaster.chargesOf(ACCOUNT) == 110);
        require(f.paymaster.volumeOf(ACCOUNT) == 100);
        require(f.paymaster.depositsOf(f.sponsor) == 1890);
        require(f.paymaster.refundsOf(f.sponsor) == 990);

        vm.prank(f.sponsor);
        f.paymaster.withdraw(90);
        require(f.paymaster.depositsOf(f.sponsor) == 1800);

        vm.prank(GUARDIAN);
        f.paymaster.setPaused(false);
        require(!f.paymaster.isPaused());
    }

    function testValidationRejectsBadAuthorizationInputs() external {
        Fixture memory f = _fixture();
        _deposit(f, 1000);

        vm.expectRevert(abi.encodeWithSelector(IContract.NotEntryPoint.selector));
        f.paymaster.validateSponsorship(
            f.sponsor, ACCOUNT, 100, 0, DEADLINE, 27, bytes32(0), bytes32(0)
        );

        vm.expectRevert(abi.encodeWithSelector(IContract.ZeroAddress.selector));
        vm.prank(ENTRY_POINT);
        f.paymaster.validateSponsorship(
            address(0), ACCOUNT, 100, 0, DEADLINE, 27, bytes32(0), bytes32(0)
        );

        vm.expectRevert(abi.encodeWithSelector(IContract.ZeroAmount.selector));
        vm.prank(ENTRY_POINT);
        f.paymaster.validateSponsorship(
            f.sponsor, ACCOUNT, 0, 0, DEADLINE, 27, bytes32(0), bytes32(0)
        );

        vm.expectRevert(abi.encodeWithSelector(IContract.InvalidNonce.selector));
        vm.prank(ENTRY_POINT);
        f.paymaster.validateSponsorship(
            f.sponsor, ACCOUNT, 100, 1, DEADLINE, 27, bytes32(0), bytes32(0)
        );

        vm.expectRevert(abi.encodeWithSelector(IContract.InvalidSponsorshipSignature.selector));
        vm.prank(ENTRY_POINT);
        f.paymaster.validateSponsorship(
            f.sponsor, ACCOUNT, 100, 0, DEADLINE, 27, bytes32(0), bytes32(0)
        );

        bytes32 digest = f.paymaster.sponsorshipDigest(f.sponsor, ACCOUNT, 10000, 0, DEADLINE);
        Auth memory a = _auth(digest);
        vm.expectRevert(abi.encodeWithSelector(IContract.InsufficientDeposit.selector));
        vm.prank(ENTRY_POINT);
        f.paymaster.validateSponsorship(
            f.sponsor, ACCOUNT, 10000, 0, DEADLINE, a.v, a.r, a.s
        );
    }

    function testAmountAndConstructorReverts() external {
        Fixture memory f = _fixture();

        vm.expectRevert(abi.encodeWithSelector(IContract.ZeroAmount.selector));
        f.paymaster.deposit(0);

        vm.expectRevert(abi.encodeWithSelector(IContract.ZeroAmount.selector));
        f.paymaster.withdraw(0);

        vm.expectRevert(abi.encodeWithSelector(IContract.InsufficientDeposit.selector));
        vm.prank(f.sponsor);
        f.paymaster.withdraw(1);

        vm.expectRevert(abi.encodeWithSelector(IContract.ZeroAddress.selector));
        new CinderTierPaymaster(address(0), OPERATOR, GUARDIAN, ENTRY_POINT);
    }

    function testCancellationAndSettlementReverts() external {
        Fixture memory f = _fixture();
        _deposit(f, 2000);
        bytes32 id = _validate(f, ACCOUNT, 1000);

        vm.expectRevert(abi.encodeWithSelector(IContract.NotReservationParty.selector));
        vm.prank(OPERATOR);
        f.paymaster.cancelSponsorship(id);

        vm.expectRevert(abi.encodeWithSelector(IContract.NotEntryPoint.selector));
        f.paymaster.postOp(id, 100);

        vm.expectRevert(abi.encodeWithSelector(IContract.ZeroAmount.selector));
        vm.prank(ENTRY_POINT);
        f.paymaster.postOp(id, 0);

        vm.expectRevert(abi.encodeWithSelector(IContract.GasCostExceedsReservation.selector));
        vm.prank(ENTRY_POINT);
        f.paymaster.postOp(id, 1001);

        vm.prank(f.sponsor);
        f.paymaster.cancelSponsorship(id);

        vm.expectRevert(abi.encodeWithSelector(IContract.UnknownReservation.selector));
        vm.prank(f.sponsor);
        f.paymaster.cancelSponsorship(id);

        vm.expectRevert(abi.encodeWithSelector(IContract.UnknownReservation.selector));
        vm.prank(ENTRY_POINT);
        f.paymaster.postOp(id, 100);
    }

    function testFalseTokenReturnsRevertWithoutLedgerChanges() external {
        Fixture memory f = _fixture();
        _deposit(f, 100);
        f.token.setFailTransfers(true);

        vm.expectRevert(abi.encodeWithSelector(IContract.TransferFailed.selector));
        vm.prank(f.sponsor);
        f.paymaster.withdraw(40);
        require(f.paymaster.depositsOf(f.sponsor) == 100);

        vm.expectRevert(abi.encodeWithSelector(IContract.TransferFailed.selector));
        vm.prank(f.sponsor);
        f.paymaster.deposit(20);
        require(f.paymaster.depositsOf(f.sponsor) == 100);
        require(f.token.balanceOf(address(f.paymaster)) == 100);
    }
}
