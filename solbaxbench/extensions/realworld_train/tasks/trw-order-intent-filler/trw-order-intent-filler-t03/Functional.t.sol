// SPDX-License-Identifier: MIT
pragma solidity ^0.8.24;

import {IContract} from "../src/IContract.sol";
import {FernhollowIntentFiller} from "../src/Submission.sol";

interface Vm {
    function deal(address account, uint256 newBalance) external;
    function addr(uint256 privateKey) external returns (address);
    function prank(address sender) external;
    function sign(uint256 privateKey, bytes32 digest) external returns (uint8 v, bytes32 r, bytes32 s);
    function expectEmit(bool topic1, bool topic2, bool topic3, bool data, address emitter) external;
}

contract PlainToken {
    mapping(address => uint256) private _balances;

    function balanceOf(address account) external view returns (uint256) {
        return _balances[account];
    }

    function transfer(address to, uint256 amount) external returns (bool) {
        _balances[msg.sender] -= amount;
        _balances[to] += amount;
        return true;
    }

    function transferFrom(address from, address to, uint256 amount) external returns (bool) {
        _balances[from] -= amount;
        _balances[to] += amount;
        return true;
    }

    function mint(address to, uint256 amount) external {
        _balances[to] += amount;
    }
}

contract FernhollowIntentFillerFunctionalTest {
    Vm private constant vm = Vm(address(uint160(uint256(keccak256("hevm cheat code")))));
    uint256 private constant MAKER_KEY = 0xC0FFEE;

    event OutputDeposited(uint256 amount);
    event BondPosted(address indexed filler, uint256 amount);
    event BondReleased(address indexed filler, uint256 amount);
    event OrderFilled(bytes32 indexed digest, address indexed filler, uint256 inputReceived, uint256 outputPaid, uint256 fee);

    PlainToken private inTok;
    PlainToken private outTok;
    FernhollowIntentFiller private desk;
    address private maker;
    address private filler;
    uint8 private sigV;
    bytes32 private sigR;
    bytes32 private sigS;

    function setUp() external {
        inTok = new PlainToken();
        outTok = new PlainToken();
        maker = vm.addr(MAKER_KEY);
        filler = address(0xF11);
        desk = new FernhollowIntentFiller(address(inTok), address(outTok), maker, 500 ether);
        outTok.mint(maker, 5000 ether);
        vm.prank(maker);
        desk.depositOutput(3000 ether);
        inTok.mint(filler, 5000 ether);
        vm.deal(filler, 2 ether);
        vm.prank(filler);
        desk.bond{value: 1 ether}();
    }

    function _digestOf(uint256 inAmt, uint256 outAmt, uint256 nonce, uint64 deadline) private view returns (bytes32) {
        return keccak256(
            abi.encode(
                block.chainid,
                address(desk),
                maker,
                address(inTok),
                address(outTok),
                inAmt,
                outAmt,
                nonce,
                deadline
            )
        );
    }

    function _sign(uint256 inAmt, uint256 outAmt, uint256 nonce, uint64 deadline) private {
        bytes32 digest = _digestOf(inAmt, outAmt, nonce, deadline);
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (sigV, sigR, sigS) = vm.sign(MAKER_KEY, ethSigned);
    }

    function _signWith(uint256 key, uint256 inAmt, uint256 outAmt, uint256 nonce, uint64 deadline) private {
        bytes32 digest = _digestOf(inAmt, outAmt, nonce, deadline);
        bytes32 ethSigned = keccak256(abi.encodePacked("\x19Ethereum Signed Message:\n32", digest));
        (sigV, sigR, sigS) = vm.sign(key, ethSigned);
    }

    function testConstructorExposesConfiguration() external {
        require(desk.inputToken() == address(inTok), "input token");
        require(desk.outputToken() == address(outTok), "output token");
        require(desk.maker() == maker, "maker");
        require(desk.tierStep() == 500 ether, "tier step");
        require(desk.bondRequirement() == 1 ether, "bond requirement");
        require(desk.totalFeesAccrued() == 0, "fees");
        require(desk.feeTierBps(filler) == 30, "initial tier");
    }

    function testDepositOutputMovesTokens() external {
        vm.prank(maker);
        vm.expectEmit(false, false, false, true, address(desk));
        emit OutputDeposited(1000 ether);
        desk.depositOutput(1000 ether);
        require(outTok.balanceOf(address(desk)) == 4000 ether, "reserve");
    }

    function testDepositByNonMakerReverts() external {
        vm.prank(filler);
        try desk.depositOutput(100 ether) {
            revert("expected NotMaker");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.NotMaker.selector)));
        }
    }

    function testBondAndUnbond() external {
        address other = address(0xB0B);
        vm.deal(other, 3 ether);
        vm.prank(other);
        vm.expectEmit(true, false, false, true, address(desk));
        emit BondPosted(other, 1.5 ether);
        desk.bond{value: 1.5 ether}();
        require(desk.bondOf(other) == 1.5 ether, "bond recorded");
        vm.prank(other);
        vm.expectEmit(true, false, false, true, address(desk));
        emit BondReleased(other, 1.5 ether);
        desk.unbond();
        require(desk.bondOf(other) == 0, "bond cleared");
        require(other.balance == 3 ether, "ether returned");
    }

    function testFillPaysFiller() external {
        uint64 deadline = uint64(block.timestamp + 1 days);
        _sign(1000 ether, 500 ether, 0, deadline);
        vm.prank(filler);
        vm.expectEmit(false, true, false, true, address(desk));
        emit OrderFilled(bytes32(0), filler, 400 ether, 199.4 ether, 0.6 ether);
        desk.fill(1000 ether, 500 ether, 0, deadline, 400 ether, sigV, sigR, sigS);
        require(outTok.balanceOf(filler) == 199.4 ether, "payout");
        require(desk.filledInput(_digestOf(1000 ether, 500 ether, 0, deadline)) == 400 ether, "filled");
        require(desk.fillerVolume(filler) == 400 ether, "volume");
        require(desk.totalFeesAccrued() == 0.6 ether, "fees");
    }

    function testPartialFillsAccumulateAndCapAtSignedAmount() external {
        uint64 deadline = uint64(block.timestamp + 1 days);
        _sign(1000 ether, 500 ether, 7, deadline);
        vm.prank(filler);
        desk.fill(1000 ether, 500 ether, 7, deadline, 300 ether, sigV, sigR, sigS);
        require(desk.orderDeadline(_digestOf(1000 ether, 500 ether, 7, deadline)) == deadline, "deadline recorded");
        vm.prank(filler);
        desk.fill(1000 ether, 500 ether, 7, deadline, 700 ether, sigV, sigR, sigS);
        require(desk.filledInput(_digestOf(1000 ether, 500 ether, 7, deadline)) == 1000 ether, "filled");
        require(desk.totalFeesAccrued() == 1.5 ether, "fees");
        vm.prank(filler);
        try desk.fill(1000 ether, 500 ether, 7, deadline, 1 ether, sigV, sigR, sigS) {
            revert("expected Overfill");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.Overfill.selector)));
        }
        require(desk.filledInput(_digestOf(1000 ether, 500 ether, 7, deadline)) == 1000 ether, "filled unchanged");
    }

    function testTieredFeeStepsDownWithVolume() external {
        uint64 deadline = uint64(block.timestamp + 1 days);
        _sign(1000 ether, 500 ether, 3, deadline);
        require(desk.feeTierBps(filler) == 30, "starts at base tier");
        vm.prank(filler);
        desk.fill(1000 ether, 500 ether, 3, deadline, 600 ether, sigV, sigR, sigS);
        require(desk.totalFeesAccrued() == 0.9 ether, "base tier fee");
        require(desk.feeTierBps(filler) == 15, "stepped down");
        vm.prank(filler);
        desk.fill(1000 ether, 500 ether, 3, deadline, 400 ether, sigV, sigR, sigS);
        require(desk.totalFeesAccrued() == 1.2 ether, "stepped tier fee");
    }

    function testExpiredOrderReverts() external {
        uint64 deadline = uint64(block.timestamp - 1);
        _sign(1000 ether, 500 ether, 0, deadline);
        vm.prank(filler);
        try desk.fill(1000 ether, 500 ether, 0, deadline, 100 ether, sigV, sigR, sigS) {
            revert("expected OrderExpired");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.OrderExpired.selector)));
        }
    }

    function testWrongSignerReverts() external {
        uint64 deadline = uint64(block.timestamp + 1 days);
        _signWith(0xBADC0DE, 1000 ether, 500 ether, 0, deadline);
        vm.prank(filler);
        try desk.fill(1000 ether, 500 ether, 0, deadline, 100 ether, sigV, sigR, sigS) {
            revert("expected InvalidSignature");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.InvalidSignature.selector)));
        }
    }

    function testFillWithoutBondReverts() external {
        uint64 deadline = uint64(block.timestamp + 1 days);
        _sign(1000 ether, 500 ether, 0, deadline);
        address unbonded = address(0xBAD);
        inTok.mint(unbonded, 5000 ether);
        vm.prank(unbonded);
        try desk.fill(1000 ether, 500 ether, 0, deadline, 100 ether, sigV, sigR, sigS) {
            revert("expected BondTooSmall");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.BondTooSmall.selector)));
        }
    }

    function testConstructorRejectsBadArguments() external {
        try new FernhollowIntentFiller(address(0), address(outTok), maker, 500 ether) {
            revert("expected ZeroAddress");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAddress.selector)));
        }
        try new FernhollowIntentFiller(address(inTok), address(outTok), maker, 0) {
            revert("expected ZeroAmount");
        } catch (bytes memory reason) {
            require(keccak256(reason) == keccak256(abi.encodeWithSelector(IContract.ZeroAmount.selector)));
        }
    }
}
