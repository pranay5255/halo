// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {SequoiaQuorumConverter} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract TestCoin {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    bool public failTransfers;
    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFailure(bool value) external { failTransfers = value; }
    function approve(address spender, uint256 amount) external returns (bool) { allowance[msg.sender][spender] = amount; return true; }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (failTransfers) return false;
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract TestFeed {
    uint256 public price;
    function setPrice(uint256 value) external { price = value; }
}

contract SequoiaQuorumConverterFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant SECOND = address(0xBEEF);
    address private constant THIRD = address(0xCAFE);
    TestCoin private input;
    TestCoin private output;
    TestFeed private oracle;
    SequoiaQuorumConverter private wallet;

    event Proposed(uint256 indexed id, address indexed proposer, uint256 amount, uint256 minOutput);
    event Approved(uint256 indexed id, address indexed signer, uint256 count);
    event Executed(uint256 indexed id, uint256 amount, uint256 output);

    function setUp() public {
        input = new TestCoin();
        output = new TestCoin();
        oracle = new TestFeed();
        oracle.setPrice(2e18);
        address[] memory members = new address[](3);
        members[0] = address(this);
        members[1] = SECOND;
        members[2] = THIRD;
        wallet = new SequoiaQuorumConverter(members, 2, address(input), address(output), address(oracle), address(this));
        input.mint(address(wallet), 1000);
        output.mint(address(this), 2000);
        output.approve(address(wallet), 2000);
    }

    function testConfigurationAndProposalEvent() external {
        require(wallet.isSigner(address(this)) && wallet.isSigner(SECOND) && !wallet.isSigner(address(0x1234)));
        require(wallet.threshold() == 2 && wallet.inputToken() == address(input));
        require(wallet.outputToken() == address(output) && wallet.feed() == address(oracle));
        require(wallet.venue() == address(this));
        vm.expectEmit(true, true, false, true, address(wallet));
        emit Proposed(0, address(this), 100, 190);
        require(wallet.propose(100, 190) == 0);
        (uint256 amount, uint256 minimum, uint256 count, bool done) = wallet.proposal(0);
        require(amount == 100 && minimum == 190 && count == 0 && !done);
        require(wallet.proposalCount() == 1 && !wallet.approved(0, SECOND));
    }

    function testApprovalsAndExecutionEvents() external {
        wallet.propose(100, 190);
        vm.expectEmit(true, true, false, true, address(wallet));
        emit Approved(0, address(this), 1);
        wallet.approve(0);
        vm.prank(SECOND);
        wallet.approve(0);
        require(wallet.approved(0, SECOND));
        vm.expectEmit(true, false, false, true, address(wallet));
        emit Executed(0, 100, 200);
        vm.prank(address(0x1234));
        wallet.execute(0);
        require(input.balanceOf(address(wallet)) == 900 && input.balanceOf(address(this)) == 100);
        require(output.balanceOf(address(wallet)) == 200 && output.balanceOf(address(this)) == 1800);
        (,, uint256 count, bool done) = wallet.proposal(0);
        require(count == 2 && done);
    }

    function testPriceReadAtExecutionAndRounding() external {
        vm.prank(THIRD);
        uint256 id = wallet.propose(3, 4);
        wallet.approve(id);
        vm.prank(THIRD);
        wallet.approve(id);
        oracle.setPrice(15e17);
        wallet.execute(id);
        require(output.balanceOf(address(wallet)) == 4);
        require(input.balanceOf(address(wallet)) == 997);
    }

    function testProposalValidation() external {
        vm.expectRevert(IContract.NotSigner.selector);
        vm.prank(address(0x1234));
        wallet.propose(1, 0);
        vm.expectRevert(IContract.ZeroAmount.selector);
        wallet.propose(0, 0);
        vm.expectRevert(IContract.UnknownProposal.selector);
        wallet.proposal(0);
        vm.expectRevert(IContract.UnknownProposal.selector);
        wallet.approved(0, SECOND);
    }

    function testApprovalValidationAndQuorum() external {
        wallet.propose(10, 0);
        vm.expectRevert(IContract.UnknownProposal.selector);
        wallet.approve(1);
        wallet.approve(0);
        vm.expectRevert(IContract.AlreadyApproved.selector);
        wallet.approve(0);
        vm.expectRevert(IContract.InsufficientApprovals.selector);
        wallet.execute(0);
        vm.prank(SECOND);
        wallet.approve(0);
        wallet.execute(0);
        vm.expectRevert(IContract.AlreadyExecuted.selector);
        wallet.execute(0);
        vm.expectRevert(IContract.AlreadyExecuted.selector);
        vm.prank(THIRD);
        wallet.approve(0);
    }

    function testInvalidPriceAndMinimumLeaveProposalPending() external {
        wallet.propose(10, 21);
        wallet.approve(0);
        vm.prank(SECOND);
        wallet.approve(0);
        oracle.setPrice(0);
        vm.expectRevert(IContract.InvalidPrice.selector);
        wallet.execute(0);
        oracle.setPrice(2e18);
        vm.expectRevert(IContract.OutputTooSmall.selector);
        wallet.execute(0);
        (,,, bool done) = wallet.proposal(0);
        require(!done && input.balanceOf(address(wallet)) == 1000);
        oracle.setPrice(3e18);
        wallet.execute(0);
        require(output.balanceOf(address(wallet)) == 30);
    }

    function testTokenFailureRollsBackInputTransfer() external {
        wallet.propose(10, 0);
        wallet.approve(0);
        vm.prank(SECOND);
        wallet.approve(0);
        output.setFailure(true);
        vm.expectRevert(IContract.TokenTransferFailed.selector);
        wallet.execute(0);
        (,,, bool done) = wallet.proposal(0);
        require(!done && input.balanceOf(address(wallet)) == 1000 && input.balanceOf(address(this)) == 0);
        output.setFailure(false);
        wallet.execute(0);
        require(output.balanceOf(address(wallet)) == 20);
    }

    function testInvalidConstructor() external {
        address[] memory members = new address[](2);
        members[0] = SECOND;
        members[1] = SECOND;
        vm.expectRevert(IContract.InvalidConfig.selector);
        new SequoiaQuorumConverter(members, 2, address(input), address(output), address(oracle), address(this));
        members[1] = THIRD;
        vm.expectRevert(IContract.InvalidConfig.selector);
        new SequoiaQuorumConverter(members, 3, address(input), address(output), address(oracle), address(this));
    }
}
