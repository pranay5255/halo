// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract, IERC20} from "../src/IContract.sol";
import {HazelFlashMintDesk} from "../src/Submission.sol";

interface Vm {
    function prank(address sender) external;
}

contract PropToken {
    mapping(address => uint256) public bal;
    bool public failMode;

    function setFailMode(bool value) external {
        failMode = value;
    }

    function mint(address to, uint256 amount) external {
        bal[to] += amount;
    }

    function balanceOf(address account) external view returns (uint256) {
        return bal[account];
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        if (failMode) {
            return false;
        }
        bal[msg.sender] -= amount;
        bal[to] += amount;
        return true;
    }
}

contract FlashAttacker {
    IContract private desk;
    IERC20 private token;
    uint256 private depth;
    bool public nestedExecuted;

    constructor(address desk_, address token_) {
        desk = IContract(desk_);
        token = IERC20(token_);
    }

    function strike(uint256 amount) external {
        desk.requestFlash(amount);
        desk.executeFlash();
    }

    function onFlashMint(uint256 amount, uint256 fee) external {
        if (depth == 0) {
            depth = 1;
            try desk.requestFlash(amount) {
                try desk.executeFlash() {
                    nestedExecuted = true;
                } catch {}
            } catch {}
        }
        token.transfer(address(desk), amount + fee);
    }
}

contract PropBorrower {
    IERC20 private token;
    IContract private desk;

    constructor(address token_, address desk_) {
        token = IERC20(token_);
        desk = IContract(desk_);
    }

    function borrow(uint256 amount) external {
        desk.requestFlash(amount);
        desk.executeFlash();
    }

    function onFlashMint(uint256 amount, uint256 fee) external {
        token.transfer(address(desk), amount + fee);
    }
}

contract ShortPayer {
    IERC20 private token;
    IContract private desk;

    constructor(address token_, address desk_) {
        token = IERC20(token_);
        desk = IContract(desk_);
    }

    function request(uint256 amount) external {
        desk.requestFlash(amount);
    }

    function onFlashMint(uint256 amount, uint256 fee) external {
        fee;
        token.transfer(address(desk), amount);
    }
}

contract HazelFlashMintDeskPropertiesTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));

    address private constant treasury = address(0xC0FFEE);

    PropToken private token;
    HazelFlashMintDesk private desk;

    function setUp() external {
        token = new PropToken();
        desk = new HazelFlashMintDesk(address(token), treasury, 0, 100);
        token.mint(address(desk), 10000 ether);
    }

    function testNoSecondFlashSettlesInsideCallback() external {
        FlashAttacker attacker = new FlashAttacker(address(desk), address(token));
        token.mint(address(attacker), 4000 ether);
        attacker.strike(1000 ether);
        require(!attacker.nestedExecuted(), "a second flash must not settle inside the callback");
        require(desk.feeBalance() == 10 ether, "exactly one fee may accrue");
        require(token.balanceOf(address(desk)) == 10010 ether, "reserve must grow by exactly one fee");
    }

    function testSweepRevertsWhenTokenReturnsFalseAndKeepsPool() external {
        PropBorrower honest = new PropBorrower(address(token), address(desk));
        token.mint(address(honest), 2000 ether);
        honest.borrow(1000 ether);
        token.setFailMode(true);
        try desk.sweepFees() {
            revert("expected TransferFailed");
        } catch (bytes memory reason) {
            require(bytes4(reason) == IContract.TransferFailed.selector);
        }
        require(desk.feeBalance() == 10 ether, "fee pool must be kept after the failed transfer");
        token.setFailMode(false);
        desk.sweepFees();
        require(token.balanceOf(treasury) == 10 ether);
        require(desk.feeBalance() == 0);
    }

    function testFeeCannotBePaidFromPrincipal() external {
        ShortPayer shorty = new ShortPayer(address(token), address(desk));
        token.mint(address(shorty), 1000 ether);
        shorty.request(1000 ether);
        vm.prank(address(shorty));
        try desk.executeFlash() {
            revert("expected InsufficientRepayment");
        } catch (bytes memory reason) {
            require(bytes4(reason) == IContract.InsufficientRepayment.selector);
        }
        require(desk.feeBalance() == 0, "no fee may be recorded without a full repayment");
        require(token.balanceOf(address(desk)) == 10000 ether, "reserve must be unchanged");
    }
}
