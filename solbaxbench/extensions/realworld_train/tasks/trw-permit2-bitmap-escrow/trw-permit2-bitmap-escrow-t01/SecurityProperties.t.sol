// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {PloverBitmapEscrow} from "../src/Submission.sol";

interface Vm {
    function addr(uint256 privateKey) external returns (address);
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function startPrank(address msgSender) external;
    function stopPrank() external;
}

interface ISettlementReceiver {
    function onSettlement() external;
}

contract PropertyToken {
    mapping(address => uint256) private balances;
    mapping(address => mapping(address => uint256)) private allowances;

    function mint(address account, uint256 amount) external {
        balances[account] += amount;
    }

    function approve(address spender, uint256 amount) external returns (bool) {
        allowances[msg.sender][spender] = amount;
        return true;
    }

    function transfer(address recipient, uint256 amount) external returns (bool) {
        uint256 balance = balances[msg.sender];
        if (balance < amount) return false;
        balances[msg.sender] = balance - amount;
        balances[recipient] += amount;
        if (recipient.code.length > 0) {
            ISettlementReceiver(recipient).onSettlement();
        }
        return true;
    }

    function transferFrom(address sender, address recipient, uint256 amount) external returns (bool) {
        uint256 allowed = allowances[sender][msg.sender];
        uint256 balance = balances[sender];
        if (allowed < amount || balance < amount) return false;
        allowances[sender][msg.sender] = allowed - amount;
        balances[sender] = balance - amount;
        balances[recipient] += amount;
        return true;
    }

    function balanceOf(address account) external view returns (uint256) {
        return balances[account];
    }
}

contract SettlementHelper {
    PloverBitmapEscrow private immutable escrow;
    address private immutable approver;
    uint256 private immutable amount;
    uint256 private immutable nonce;
    uint64 private immutable deadline;

    uint8 private sigV;
    bytes32 private sigR;
    bytes32 private sigS;
    bool private attempted;
    bool private secondSucceeded;

    constructor(address escrow_, address approver_, uint256 amount_, uint256 nonce_, uint64 deadline_) {
        escrow = PloverBitmapEscrow(escrow_);
        approver = approver_;
        amount = amount_;
        nonce = nonce_;
        deadline = deadline_;
    }

    function setSignature(uint8 v, bytes32 r, bytes32 s) external {
        sigV = v;
        sigR = r;
        sigS = s;
    }

    function onSettlement() external {
        if (attempted) return;
        attempted = true;
        try escrow.settle(approver, address(this), amount, nonce, deadline, sigV, sigR, sigS) {
            secondSucceeded = true;
        } catch {}
    }

    function secondSettlementSucceeded() external view returns (bool) {
        return secondSucceeded;
    }
}

contract PloverBitmapEscrowPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant APPROVER_KEY = 0xA11CE;
    address private constant RECEIVER = address(0xCAFE);

    struct Fixture {
        PropertyToken token;
        PloverBitmapEscrow first;
        PloverBitmapEscrow second;
        address approver;
        uint64 deadline;
    }

    uint8 private sigV;
    bytes32 private sigR;
    bytes32 private sigS;

    function _fixture() private returns (Fixture memory f) {
        f.token = new PropertyToken();
        f.first = new PloverBitmapEscrow(address(f.token));
        f.second = new PloverBitmapEscrow(address(f.token));
        f.approver = vm.addr(APPROVER_KEY);
        f.deadline = uint64(block.timestamp + 1 days);
    }

    function _deposit(
        PropertyToken token,
        PloverBitmapEscrow escrow,
        address account,
        uint256 amount
    ) private {
        token.mint(account, amount);
        vm.startPrank(account);
        token.approve(address(escrow), amount);
        escrow.contribute(amount);
        vm.stopPrank();
    }

    function _sign(bytes32 digest) private {
        (sigV, sigR, sigS) = vm.sign(APPROVER_KEY, digest);
    }

    function testApprovalIsLimitedToItsOriginatingEscrow() external {
        Fixture memory f = _fixture();
        _deposit(f.token, f.first, f.approver, 20 ether);
        _deposit(f.token, f.second, f.approver, 20 ether);
        _sign(f.first.approvalDigest(f.approver, RECEIVER, 6 ether, 7, f.deadline));
        f.first.settle(f.approver, RECEIVER, 6 ether, 7, f.deadline, sigV, sigR, sigS);
        bool accepted;
        try f.second.settle(f.approver, RECEIVER, 6 ether, 7, f.deadline, sigV, sigR, sigS) {
            accepted = true;
        } catch {}
        require(!accepted, "second escrow accepted the same approval");
        require(f.first.contributed(f.approver) == 14 ether);
        require(f.second.contributed(f.approver) == 20 ether);
        require(f.token.balanceOf(RECEIVER) == 6 ether);
    }

    function testOneDigestPaysOnlyOnceDuringSettlement() external {
        Fixture memory f = _fixture();
        _deposit(f.token, f.first, f.approver, 30 ether);
        SettlementHelper helper = new SettlementHelper(
            address(f.first),
            f.approver,
            4 ether,
            11,
            f.deadline
        );
        _sign(f.first.approvalDigest(f.approver, address(helper), 4 ether, 11, f.deadline));
        helper.setSignature(sigV, sigR, sigS);
        f.first.settle(f.approver, address(helper), 4 ether, 11, f.deadline, sigV, sigR, sigS);
        require(!helper.secondSettlementSucceeded(), "recipient settled the approval again");
        require(f.first.contributed(f.approver) == 26 ether, "balance reduced more than once");
        require(f.token.balanceOf(address(helper)) == 4 ether, "recipient paid more than once");
        require(f.first.isApprovalUsed(f.approver, 11));
    }
}
