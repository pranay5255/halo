// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {WrenMerkleConversionDrop} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
    function expectRevert(bytes4 selector) external;
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract TestToken {
    mapping(address => uint256) public balanceOf;
    mapping(address => mapping(address => uint256)) public allowance;
    bool public fail;

    function mint(address to, uint256 amount) external { balanceOf[to] += amount; }
    function setFail(bool value) external { fail = value; }
    function approve(address spender, uint256 amount) external returns (bool) {
        allowance[msg.sender][spender] = amount;
        return true;
    }
    function transfer(address to, uint256 amount) external returns (bool) {
        if (fail) return false;
        balanceOf[msg.sender] -= amount;
        balanceOf[to] += amount;
        return true;
    }
    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        if (fail) return false;
        allowance[from][msg.sender] -= amount;
        balanceOf[from] -= amount;
        balanceOf[to] += amount;
        return true;
    }
}

contract TestFeed {
    uint256 private value;
    constructor(uint256 value_) { value = value_; }
    function quote() external view returns (uint256) { return value; }
}

contract WrenConversionFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    address private constant ALICE = address(0xA11CE);
    address private constant BOB = address(0xB0B);
    uint256 private constant ALICE_AMOUNT = 2 ether;
    uint256 private constant BOB_AMOUNT = 3 ether;
    event Converted(address indexed account, uint256 inputAmount, uint256 outputAmount);
    event FeedChanged(address indexed feed);

    function leaf(address account, uint256 amount) private pure returns (bytes32) {
        return keccak256(abi.encode(account, amount));
    }
    function pair(bytes32 a, bytes32 b) private pure returns (bytes32) {
        return a < b ? keccak256(abi.encodePacked(a, b)) : keccak256(abi.encodePacked(b, a));
    }
    function setup() private returns (WrenMerkleConversionDrop drop, TestToken input, TestToken output, TestFeed feed) {
        input = new TestToken();
        output = new TestToken();
        feed = new TestFeed(2 ether);
        drop = new WrenMerkleConversionDrop(address(input), address(output), address(feed), pair(leaf(ALICE, ALICE_AMOUNT), leaf(BOB, BOB_AMOUNT)));
        input.mint(ALICE, ALICE_AMOUNT);
        input.mint(BOB, BOB_AMOUNT);
        output.mint(address(drop), 20 ether);
        vm.prank(ALICE);
        input.approve(address(drop), ALICE_AMOUNT);
        vm.prank(BOB);
        input.approve(address(drop), BOB_AMOUNT);
    }
    function aliceProof() private pure returns (bytes32[] memory p) {
        p = new bytes32[](1);
        p[0] = leaf(BOB, BOB_AMOUNT);
    }
    function bobProof() private pure returns (bytes32[] memory p) {
        p = new bytes32[](1);
        p[0] = leaf(ALICE, ALICE_AMOUNT);
    }

    function testConversionEmitsAndMovesBothAssets() external {
        (WrenMerkleConversionDrop drop, TestToken input, TestToken output,) = setup();
        vm.expectEmit(true, false, false, true, address(drop));
        emit Converted(ALICE, ALICE_AMOUNT, 4 ether);
        vm.prank(ALICE);
        drop.claim(ALICE_AMOUNT, aliceProof());
        require(drop.claimed(ALICE));
        require(input.balanceOf(ALICE) == 0 && input.balanceOf(address(drop)) == ALICE_AMOUNT);
        require(output.balanceOf(ALICE) == 4 ether && output.balanceOf(address(drop)) == 16 ether);
    }

    function testMultipleAccountsClaimIndependently() external {
        (WrenMerkleConversionDrop drop,, TestToken output,) = setup();
        vm.prank(BOB);
        drop.claim(BOB_AMOUNT, bobProof());
        vm.prank(ALICE);
        drop.claim(ALICE_AMOUNT, aliceProof());
        require(drop.claimed(ALICE) && drop.claimed(BOB));
        require(output.balanceOf(BOB) == 6 ether && output.balanceOf(ALICE) == 4 ether);
    }

    function testAdminUpdatesFeedAndViews() external {
        (WrenMerkleConversionDrop drop, TestToken input, TestToken output, TestFeed feed) = setup();
        require(drop.admin() == address(this));
        require(drop.inputToken() == address(input) && drop.outputToken() == address(output));
        require(drop.feed() == address(feed));
        require(drop.root() == pair(leaf(ALICE, ALICE_AMOUNT), leaf(BOB, BOB_AMOUNT)));
        TestFeed replacement = new TestFeed(15e17);
        vm.expectEmit(true, false, false, true, address(drop));
        emit FeedChanged(address(replacement));
        drop.setFeed(address(replacement));
        require(drop.feed() == address(replacement));
        vm.prank(ALICE);
        drop.claim(ALICE_AMOUNT, aliceProof());
        require(output.balanceOf(ALICE) == 3 ether);
    }

    function testInvalidProofReverts() external {
        (WrenMerkleConversionDrop drop,,,) = setup();
        vm.expectRevert(IContract.InvalidProof.selector);
        vm.prank(ALICE);
        drop.claim(ALICE_AMOUNT + 1, aliceProof());
        require(!drop.claimed(ALICE));
    }

    function testSecondClaimReverts() external {
        (WrenMerkleConversionDrop drop,,,) = setup();
        vm.prank(ALICE);
        drop.claim(ALICE_AMOUNT, aliceProof());
        vm.expectRevert(IContract.AlreadyClaimed.selector);
        vm.prank(ALICE);
        drop.claim(ALICE_AMOUNT, aliceProof());
    }

    function testZeroAmountAndZeroOutputRevert() external {
        (WrenMerkleConversionDrop drop,,,) = setup();
        vm.expectRevert(IContract.ZeroAmount.selector);
        vm.prank(ALICE);
        drop.claim(0, aliceProof());
        TestFeed zeroFeed = new TestFeed(0);
        drop.setFeed(address(zeroFeed));
        vm.expectRevert(IContract.ZeroAmount.selector);
        vm.prank(ALICE);
        drop.claim(ALICE_AMOUNT, aliceProof());
        require(!drop.claimed(ALICE));
    }

    function testOutputTransferFailureRollsBackInputAndClaim() external {
        (WrenMerkleConversionDrop drop, TestToken input, TestToken output,) = setup();
        output.setFail(true);
        vm.expectRevert(IContract.TransferFailed.selector);
        vm.prank(ALICE);
        drop.claim(ALICE_AMOUNT, aliceProof());
        require(!drop.claimed(ALICE));
        require(input.balanceOf(ALICE) == ALICE_AMOUNT && input.balanceOf(address(drop)) == 0);
    }

    function testZeroFeedRejected() external {
        (WrenMerkleConversionDrop drop,,,) = setup();
        vm.expectRevert(IContract.ZeroAddress.selector);
        drop.setFeed(address(0));
    }

    function testSingleLeafAndRoundingDown() external {
        TestToken input = new TestToken();
        TestToken output = new TestToken();
        TestFeed feed = new TestFeed(15e17);
        WrenMerkleConversionDrop drop = new WrenMerkleConversionDrop(address(input), address(output), address(feed), leaf(ALICE, 3));
        input.mint(ALICE, 3);
        output.mint(address(drop), 10);
        vm.prank(ALICE);
        input.approve(address(drop), 3);
        bytes32[] memory proof = new bytes32[](0);
        vm.prank(ALICE);
        drop.claim(3, proof);
        require(output.balanceOf(ALICE) == 4);
    }
}
